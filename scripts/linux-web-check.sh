#!/usr/bin/env bash
# Checks a deployed stacks/linux-web from outside its VPC, in the account and Region you are signed
# in to. It only reads, apart from one command it runs on the instances and one call of the probe.
#
#   1. Every instance the Auto Scaling group wants is in service and healthy.
#   2. Systems Manager reaches each of them, with no way in and no SSH key: it runs a command that
#      asks the page's service whether it is up and gets the page on the instance itself.
#   3. The probe function, which is inside the VPC, gets the page from the load balancer over HTTPS
#      with a certificate it trusts, and is sent to HTTPS when it asks over plain HTTP.
#
# Usage: linux-web-check.sh [workspace] [short] [loc]     (dev, ldo and euw2 when left out)
# Exit:  0 all of it holds, 1 something does not. On a failure it prints what the group last did,
#        the health of the targets and the end of one instance's console output.
# Twelve-digit numbers in what AWS answers are not printed.
set -u -o pipefail

workspace=${1:-dev}
short=${2:-ldo}
loc=${3:-euw2}

stem="${short}-${loc}-${workspace}-web"
asg="asg-${stem}-001"
target_group="tg-${stem}-001"
probe="lambda-${stem}-probe"

hide() { sed -E 's/[0-9]{12}/<account>/g'; }

instances=()

diagnose() {
  echo
  echo "== What the group last did"
  aws autoscaling describe-scaling-activities --auto-scaling-group-name "$asg" --max-items 5 \
    --query 'Activities[].[StartTime,StatusCode,Description,StatusMessage]' --output text 2>&1 | hide

  echo "== Health of the targets"
  local arn
  if arn=$(aws elbv2 describe-target-groups --names "$target_group" --query 'TargetGroups[0].TargetGroupArn' --output text 2> /dev/null); then
    aws elbv2 describe-target-health --target-group-arn "$arn" \
      --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State,TargetHealth.Reason,TargetHealth.Description]' --output text 2>&1 | hide
  else
    echo "No target group named ${target_group}."
  fi

  local instance=${instances[0]:-}
  if [ -z "$instance" ]; then
    instance=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$asg" \
      --query 'AutoScalingGroups[0].Instances[0].InstanceId' --output text 2> /dev/null)
  fi
  if [ -n "$instance" ] && [ "$instance" != "None" ]; then
    echo "== End of the console output of ${instance}"
    aws ec2 get-console-output --instance-id "$instance" --latest --query Output --output text 2>&1 | tail -n 40 | hide
  fi
}

fail() {
  echo "FAIL: $*" >&2
  diagnose
  exit 1
}

echo "== Auto Scaling group ${asg}"
group=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$asg" --query 'AutoScalingGroups[0]' --output json) || fail "could not read the group"
[ "$group" != "null" ] || fail "there is no Auto Scaling group named ${asg}"

desired=$(jq -r '.DesiredCapacity' <<< "$group")
jq -r '.Instances[] | "  \(.InstanceId)  \(.AvailabilityZone)  \(.LifecycleState)  \(.HealthStatus)"' <<< "$group"
mapfile -t instances < <(jq -r '.Instances[] | select(.LifecycleState == "InService" and .HealthStatus == "Healthy") | .InstanceId' <<< "$group")
echo "In service and healthy: ${#instances[@]} of ${desired}"
[ "$desired" -ge 1 ] || fail "the group wants no instances"
[ "${#instances[@]}" -ge "$desired" ] || fail "the group wants ${desired} instances and ${#instances[@]} are in service"

echo
echo "== Systems Manager"
# An instance registers with Systems Manager a little after it starts.
online=0
for _ in $(seq 1 30); do
  online=$(aws ssm describe-instance-information --filters "Key=InstanceIds,Values=$(IFS=,; echo "${instances[*]}")" \
    --query "length(InstanceInformationList[?PingStatus=='Online'])" --output text 2> /dev/null) || online=0
  [ "$online" -eq "${#instances[@]}" ] && break
  sleep 10
done
echo "Online: ${online} of ${#instances[@]}"
[ "$online" -eq "${#instances[@]}" ] || fail "Systems Manager reaches ${online} of ${#instances[@]} instances"

command_id=$(aws ssm send-command --document-name AWS-RunShellScript --instance-ids "${instances[@]}" \
  --comment "linux-web check" \
  --parameters '{"commands":["systemctl is-active web.service","curl -fsS http://localhost:8080/status.json"]}' \
  --query Command.CommandId --output text) || fail "could not send the command"

invocations='[]'
for _ in $(seq 1 30); do
  sleep 3
  invocations=$(aws ssm list-command-invocations --command-id "$command_id" --details \
    --query 'CommandInvocations[].{instance:InstanceId,status:Status,output:CommandPlugins[0].Output}' --output json) || continue
  finished=$(jq '[.[] | select(.status | IN("Pending", "InProgress", "Delayed") | not)] | length' <<< "$invocations")
  [ "$finished" -eq "${#instances[@]}" ] && break
done
jq -r '.[] | "  \(.instance)  \(.status)  \((.output // "") | gsub("\\s+"; " "))"' <<< "$invocations" | hide
succeeded=$(jq '[.[] | select(.status == "Success")] | length' <<< "$invocations")
[ "$succeeded" -eq "${#instances[@]}" ] || fail "the command succeeded on ${succeeded} of ${#instances[@]} instances"

echo
echo "== Probe ${probe}"
result=$(mktemp)
trap 'rm -f "$result"' EXIT
ok=false
# A load balancer's name takes a moment to resolve everywhere after it is made.
for attempt in 1 2 3; do
  error=$(aws lambda invoke --function-name "$probe" --query FunctionError --output text "$result") || fail "could not call the probe"
  [ "$error" = "None" ] || fail "the probe raised an error: $(hide < "$result")"
  ok=$(jq -r '.ok' "$result")
  [ "$ok" = "true" ] && break
  echo "Attempt ${attempt}: $(jq -c . "$result" | hide)"
  sleep 15
done
jq . "$result" | hide
[ "$ok" = "true" ] || fail "the probe did not get the page"
echo "Instances that answered: $(jq '.https.instances | length' "$result") of ${#instances[@]}"

echo
echo "All of it holds."
