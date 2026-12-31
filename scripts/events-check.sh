#!/usr/bin/env bash
# Checks a deployed stacks/events in the account and Region you are signed in to, by following one
# new object and one tick to where they should end up. It only reads, apart from one small object it
# puts in the stack's bucket and the messages it takes off the stack's queues.
#
#   1. The bucket, the three queues, the function and its log group are there.
#   2. An object is put in the bucket, under incoming/.
#   3. The objects queue gets a message from S3 that names it.
#   4. The ticks queue gets an event from the rule that runs on a schedule.
#   5. The function writes a line about the object, which the other rule handed it.
#   6. The undelivered queue is empty: there is no event that a rule could not deliver.
#
# Usage: events-check.sh [workspace] [short] [loc]     (dev, ldo and euw2 when left out)
# Needs: aws and jq.
# Exit:  0 all of it holds, 1 something does not. Every step runs, whatever came of the one before.
# It prints names only. The messages hold the account number, so none is printed, and account
# numbers, ARNs and addresses are taken out of the errors.
set -u -o pipefail

workspace=${1:-dev}
short=${2:-ldo}
loc=${3:-euw2}

stem="${short}-${loc}-${workspace}-evt"
objects_queue="sqs-${stem}-objects"
ticks_queue="sqs-${stem}-ticks"
undelivered_queue="sqs-${stem}-undelivered"
objects_rule="rule-${stem}-objects"
ticks_rule="rule-${stem}-ticks"
function="lambda-${stem}-events"
log_group="/${short}/${workspace}/evt/events"

# Seconds to wait for each delivery, and seconds S3 takes to act on the notifications of a new bucket:
# https://docs.aws.amazon.com/AmazonS3/latest/userguide/enable-event-notifications-eventbridge.html
patience=150
settle=300

for tool in aws jq; do
  command -v "$tool" > /dev/null || { echo "FAIL: this script needs ${tool}." >&2; exit 1; }
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

table=()
failed=0
answer='{}'

now() { date +%s; }

hide() { sed -E 's#https?://[^[:space:]",)]+#<address>#g; s/arn:[^[:space:]",)]+/<arn>/g; s/[0-9]{12}/<account>/g'; }

# ask <aws arguments...>: what AWS answers. why: what went wrong when it answered with an error.
ask() { aws "$@" 2> "$work/error"; }
why() { tr -s '[:space:]' ' ' < "$work/error" | hide | sed 's/ $//'; }

# result <PASS|FAIL> <step> <what was seen>: a line now, and a row of the table at the end.
result() {
  echo "$1: $3"
  table+=("$1|$2|$3")
  [ "$1" = "PASS" ] || failed=1
}

# receive <queue address> <deadline> <seconds hidden>: puts up to ten messages in $answer. It waits
# for one for up to 20 seconds, the most SQS allows, and not past the deadline by more than one.
receive() {
  local wait=$(($2 - $(now)))
  [ "$wait" -gt 20 ] && wait=20
  [ "$wait" -lt 1 ] && wait=1
  answer=$(ask sqs receive-message --queue-url "$1" --max-number-of-messages 10 --wait-time-seconds "$wait" --visibility-timeout "$3" \
    --message-system-attribute-names SentTimestamp --message-attribute-names All --output json) || return 1
  [ -n "$answer" ] || answer='{}'
}

# remove <queue address> <JSON array of receipt handles>: takes those messages off the queue.
remove() {
  local entries
  entries=$(jq -c 'to_entries | map({Id: (.key | tostring), ReceiptHandle: .value})' <<< "$2")
  [ "$entries" = "[]" ] && return 0
  ask sqs delete-message-batch --queue-url "$1" --entries "$entries" > /dev/null || echo "  Could not take messages off the queue: $(why)"
}

# attribute <queue address> <name>: one of the queue's attributes.
attribute() { ask sqs get-queue-attributes --queue-url "$1" --attribute-names "$2" --query "Attributes.$2" --output text; }

waiting() {
  local count
  count=$(attribute "$1" ApproximateNumberOfMessages) || count="unknown"
  echo "  Messages in the queue (ApproximateNumberOfMessages): ${count}"
}

# deliveries <rule>: the rule, and what CloudWatch has on it. EventBridge sends no zeros.
deliveries() {
  local rule metric sum
  rule=$(ask events describe-rule --name "$1" --query '[State,ScheduleExpression]' --output json | jq -r 'map(select(. != null)) | join(", ")') || rule=""
  echo "  ${1}: ${rule:-could not be read}"
  echo "  Its metrics for the last 10 minutes, which can be a few minutes late:"
  for metric in Invocations FailedInvocations InvocationsSentToDlq InvocationsFailedToBeSentToDlq; do
    sum=$(ask cloudwatch get-metric-statistics --namespace AWS/Events --metric-name "$metric" --dimensions "Name=RuleName,Value=$1" \
      --start-time "$(jq -rn 'now - 600 | floor | todate')" --end-time "$(jq -rn 'now | floor | todate')" --period 60 --statistics Sum \
      --query 'Datapoints[].Sum' --output json | jq -r 'if length == 0 then "none" else add end') || sum=""
    echo "    ${metric}: ${sum:-could not be read}"
  done
}

echo "== Stack ${stem}"
missing=()

# The bucket's name ends in six characters worked out from the account id.
bucket="" created=0
if buckets=$(ask s3api list-buckets --output json); then
  IFS=$'\t' read -r bucket created < <(jq -r --arg name "s3-${stem}-" '
    [.Buckets[]? | select(.Name | test("^" + $name + "[0-9a-f]{6}$"))][0] // empty
    | [.Name, (.CreationDate | try (sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601) catch (now | floor))] | @tsv' <<< "$buckets")
else
  echo "  Could not list the buckets: $(why)"
fi
echo "  bucket     ${bucket:-not found}"
[ -n "$bucket" ] || missing+=("the bucket")

objects_url="" ticks_url="" undelivered_url=""
for queue in "$objects_queue" "$ticks_queue" "$undelivered_queue"; do
  url=$(ask sqs get-queue-url --queue-name "$queue" --query QueueUrl --output text) || url=""
  if [ -n "$url" ]; then echo "  queue      ${queue}"; else echo "  queue      ${queue}: not found: $(why)"; missing+=("$queue"); fi
  case $queue in
    "$objects_queue") objects_url=$url ;;
    "$ticks_queue") ticks_url=$url ;;
    *) undelivered_url=$url ;;
  esac
done

if state=$(ask lambda get-function-configuration --function-name "$function" --query State --output text); then
  echo "  function   ${function}, ${state}"
else
  echo "  function   ${function}: not found: $(why)"
  missing+=("the function")
fi

group=$(ask logs describe-log-groups --log-group-name-prefix "$log_group" --output json | jq -r --arg name "$log_group" '.logGroups[]? | select(.logGroupName == $name) | .logGroupName') || group=""
echo "  log group  ${group:-${log_group}: not found}"
[ -n "$group" ] || missing+=("the log group")

if [ "${#missing[@]}" -eq 0 ]; then
  result PASS "Stack" "the bucket, three queues, the function and its log group are there"
else
  result FAIL "Stack" "not found: $(printf '%s, ' "${missing[@]}" | sed 's/, $//')"
fi

echo
echo "== Object"
key=""
if [ -z "$bucket" ]; then
  result FAIL "Object" "there is no bucket to put it in"
else
  age=$(($(now) - created))
  if [ "$age" -lt "$settle" ]; then
    echo "The bucket is ${age} seconds old, and its notifications take about five minutes to take effect: waiting $((settle - age)) seconds."
    sleep $((settle - age))
  fi
  put_at=$(now)
  key="incoming/check-${put_at}.txt"
  echo "Put here by scripts/events-check.sh, to see who is told of it." > "$work/object"
  if ask s3api put-object --bucket "$bucket" --key "$key" --body "$work/object" --content-type text/plain > /dev/null; then
    result PASS "Object" "${key} is in the bucket"
  else
    result FAIL "Object" "could not put ${key} in the bucket: $(why)"
    key=""
  fi
fi

echo
echo "== Objects queue ${objects_queue}"
if [ -z "$objects_url" ] || [ -z "$key" ]; then
  result FAIL "Objects queue" "there is no queue to read or no object to look for"
else
  started=$(now) error="" kinds='[]'
  while [ "$(now)" -lt $((started + patience)) ]; do
    # Hidden for as long as this step can take, so that a message about another object is read once
    # and is back in the queue afterwards. S3 writes a key as in a web address.
    receive "$objects_url" $((started + patience)) "$patience" || { error=$(why); break; }
    batch=$(jq -c --arg key "$key" '
      [(.Messages // [])[]
        | (.Body | try fromjson catch {} | if type == "object" then . else {} end) as $body
        | [$body.Records[]?.s3.object.key | strings | gsub("%2F"; "/"; "i")] as $keys
        | {
            handle: .ReceiptHandle,
            kind: (
              if $body.Event == "s3:TestEvent" then "test message of S3"
              elif any($keys[]; . == $key) then "this object"
              elif any($keys[]; startswith("incoming/check-")) then "object of an earlier check"
              elif ($keys | length) > 0 then "another object"
              else "something else" end
            )
          }]' <<< "$answer")
    remove "$objects_url" "$(jq -c '[.[] | select(.kind != "another object" and .kind != "something else") | .handle]' <<< "$batch")"
    kinds=$(jq -c --argjson batch "$batch" '. + [$batch[].kind]' <<< "$kinds")
    jq -e 'any(. == "this object")' <<< "$kinds" > /dev/null && break
  done
  jq -r 'group_by(.)[] | "  Read: \(.[0]), \(length)"' <<< "$kinds"
  if [ -n "$error" ]; then
    result FAIL "Objects queue" "could not read the queue: ${error}"
  elif jq -e 'any(. == "this object")' <<< "$kinds" > /dev/null; then
    result PASS "Objects queue" "S3 told it of ${key} within $(($(now) - started)) seconds"
  else
    waiting "$objects_url"
    result FAIL "Objects queue" "no message about ${key} in ${patience} seconds"
  fi
fi

echo
echo "== Ticks queue ${ticks_queue}"
if [ -z "$ticks_url" ]; then
  result FAIL "Ticks queue" "there is no queue to read"
else
  # A tick from before the queue last changed says nothing about the queue as it is now.
  changed=$(attribute "$ticks_url" LastModifiedTimestamp)
  [[ "$changed" =~ ^[0-9]+$ ]] || changed=0
  started=$(now) error="" fresh=0 old=0 other=0
  while [ "$(now)" -lt $((started + patience)) ]; do
    receive "$ticks_url" $((started + patience)) "$patience" || { error=$(why); break; }
    batch=$(jq -c --argjson changed "$changed" '
      [(.Messages // [])[]
        | (.Body | try fromjson catch {} | if type == "object" then . else {} end) as $body
        | {
            handle: .ReceiptHandle,
            kind: (
              if $body["detail-type"] != "Scheduled Event" then "other"
              elif ((.Attributes.SentTimestamp // "0") | tonumber) / 1000 >= $changed then "fresh"
              else "old" end
            )
          }]' <<< "$answer")
    remove "$ticks_url" "$(jq -c '[.[] | select(.kind != "other") | .handle]' <<< "$batch")"
    fresh=$((fresh + $(jq '[.[] | select(.kind == "fresh")] | length' <<< "$batch")))
    old=$((old + $(jq '[.[] | select(.kind == "old")] | length' <<< "$batch")))
    other=$((other + $(jq '[.[] | select(.kind == "other")] | length' <<< "$batch")))
    [ "$fresh" -gt 0 ] && break
  done
  echo "  Read: ticks, ${fresh}; ticks from before the queue last changed, ${old}; something else, ${other}"
  if [ -n "$error" ]; then
    result FAIL "Ticks queue" "could not read the queue: ${error}"
  elif [ "$fresh" -gt 0 ]; then
    result PASS "Ticks queue" "a Scheduled Event is there, within $(($(now) - started)) seconds"
  else
    waiting "$ticks_url"
    deliveries "$ticks_rule"
    result FAIL "Ticks queue" "no Scheduled Event in ${patience} seconds"
  fi
fi

echo
echo "== Function ${function}"
if [ -z "$group" ] || [ -z "$key" ]; then
  result FAIL "Function" "there is no log group to read or no object to look for"
else
  started=$(now) error="" line=""
  while :; do
    lines=$(ask logs filter-log-events --log-group-name "$log_group" --start-time $(((put_at - 60) * 1000)) --filter-pattern "\"${key}\"" \
      --query 'events[].message' --output json) || { error=$(why); break; }
    line=$(jq -r --arg key "$key" '[.[]? | fromjson? | select(.key? == $key)][0] // empty | "\(.["detail-type"]) from \(.source)"' <<< "$lines")
    [ -n "$line" ] && break
    [ "$(now)" -lt $((started + patience)) ] || break
    sleep 10
  done
  if [ -n "$error" ]; then
    result FAIL "Function" "could not read the log group: ${error}"
  elif [ -n "$line" ]; then
    result PASS "Function" "it wrote a line about ${key}: ${line}"
  else
    deliveries "$objects_rule"
    result FAIL "Function" "no line about ${key} in its log group in ${patience} seconds"
  fi
fi

echo
echo "== Undelivered queue ${undelivered_queue}"
if [ -z "$undelivered_url" ]; then
  result FAIL "Undelivered queue" "there is no queue to read"
elif ! count=$(attribute "$undelivered_url" ApproximateNumberOfMessages); then
  result FAIL "Undelivered queue" "could not read the queue: $(why)"
elif [ "$count" = "0" ]; then
  result PASS "Undelivered queue" "ApproximateNumberOfMessages is 0"
else
  # The message stays in the queue, and is not hidden from whoever looks next.
  if receive "$undelivered_url" $(($(now) + 20)) 0; then
    jq -r '(.Messages // [])[:1][]
      | (.MessageAttributes // {}) as $why
      | "  One of them, sent at \((.Attributes.SentTimestamp // "0") | tonumber / 1000 | floor | todate):",
        "    rule: \($why.RULE_ARN.StringValue // "not given" | split("/") | last)",
        "    ERROR_CODE: \($why.ERROR_CODE.StringValue // "not given")",
        "    ERROR_MESSAGE: \($why.ERROR_MESSAGE.StringValue // "not given")",
        "    its message attributes: \($why | keys | join(", "))"' <<< "$answer" | hide
  else
    echo "  Could not read a message: $(why)"
  fi
  result FAIL "Undelivered queue" "ApproximateNumberOfMessages is ${count}"
fi

echo
echo "== Result"
for row in "${table[@]}"; do
  IFS='|' read -r outcome step seen <<< "$row"
  printf '%-6s%-19s%s\n' "$outcome" "$step" "$seen"
done
echo
[ "$failed" -eq 0 ] || { echo "Something does not hold."; exit 1; }
echo "All of it holds."
