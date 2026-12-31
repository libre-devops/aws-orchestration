#!/usr/bin/env bash
# Checks a deployed stacks/linux-ansible from outside its VPC, in the account and Region you are
# signed in to. It only reads, apart from one command it runs on the servers.
#
#   1. Every server of the config is running, with no public address and no key pair, and its
#      security groups let nothing in.
#   2. Systems Manager reaches each of them.
#   3. On each server, asked through Run Command and not through Ansible: Python answers, sshd runs
#      with every setting the config gives the libre_devops.ssh_bootstrap role, and no key of a
#      session is left in an authorized_keys file.
#   4. No Session Manager session to a server is still open.
#
# Usage: linux-ansible-check.sh [workspace] [short] [loc] [config file]
#        (dev, ldo, euw2 and stacks/linux-ansible/config/linux-ansible.yaml when left out)
# Needs: aws, jq and yq.
# Exit:  0 all of it holds, 1 something does not. On a failure it prints what Systems Manager knows
#        of the servers and the end of one server's console output.
# Twelve-digit numbers in what AWS answers are not printed.
set -u -o pipefail

workspace=${1:-dev}
short=${2:-ldo}
loc=${3:-euw2}
config=${4:-$(dirname "$0")/../stacks/linux-ansible/config/linux-ansible.yaml}

stem="${short}-${loc}-${workspace}-ansible"

hide() { sed -E 's/[0-9]{12}/<account>/g'; }

instances=()

diagnose() {
  echo
  echo "== What Systems Manager knows of the servers"
  if [ "${#instances[@]}" -gt 0 ]; then
    aws ssm describe-instance-information --filters "Key=InstanceIds,Values=$(IFS=,; echo "${instances[*]}")" \
      --query 'InstanceInformationList[].[InstanceId,PingStatus,LastPingDateTime,PlatformName,PlatformVersion,AgentVersion]' --output text 2>&1 | hide
    echo "== End of the console output of ${instances[0]}"
    aws ec2 get-console-output --instance-id "${instances[0]}" --latest --query Output --output text 2>&1 | tail -n 40 | hide
  else
    echo "No servers were found."
  fi
}

fail() {
  echo "FAIL: $*" >&2
  diagnose
  exit 1
}

for tool in aws jq yq; do
  command -v "$tool" > /dev/null || { echo "FAIL: this script needs ${tool}." >&2; exit 1; }
done
[ -f "$config" ] || { echo "FAIL: there is no config file ${config}." >&2; exit 1; }

mapfile -t wanted < <(yq -r '.servers | keys | .[]' "$config" | sort)
[ "${#wanted[@]}" -ge 1 ] || { echo "FAIL: ${config} has no servers." >&2; exit 1; }

# What sshd -T has to say: its keys are lowercase, and a true or false of the YAML is yes or no.
expected=$(yq -o=json '.configure.vars.ssh_bootstrap_sshd_settings // {}' "$config" | jq -c '
  with_entries(select(.key | test("^[A-Za-z0-9]+$"))
    | .key |= ascii_downcase
    | .value |= (if . == true then "yes" elif . == false then "no" elif type == "array" then (map(tostring) | join(" ")) else tostring end | ascii_downcase))') \
  || { echo "FAIL: could not read the sshd settings in ${config}." >&2; exit 1; }

echo "== Servers of ${stem}"
found=$(aws ec2 describe-instances \
  --filters "Name=tag:Name,Values=ec2-${stem}-*" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query 'Reservations[].Instances[].{id:InstanceId,name:Tags[?Key==`Name`]|[0].Value,state:State.Name,zone:Placement.AvailabilityZone,public:PublicIpAddress,key:KeyName,groups:SecurityGroups[].GroupId}' \
  --output json) || fail "could not list the instances"

jq -r 'sort_by(.name)[] | "  \(.name)  \(.id)  \(.zone)  \(.state)  public address: \(.public // "none")  key pair: \(.key // "none")"' <<< "$found"
mapfile -t instances < <(jq -r 'sort_by(.name)[] | .id' <<< "$found")

for name in "${wanted[@]}"; do
  count=$(jq --arg name "ec2-${stem}-${name}" '[.[] | select(.name == $name and .state == "running")] | length' <<< "$found")
  [ "$count" -eq 1 ] || fail "the config has a server ${name}, and ${count} running instances are named ec2-${stem}-${name}"
done
[ "${#instances[@]}" -eq "${#wanted[@]}" ] || fail "the config has ${#wanted[@]} servers and the stack has ${#instances[@]} instances"

exposed=$(jq '[.[] | select(.public != null or .key != null)] | length' <<< "$found")
[ "$exposed" -eq 0 ] || fail "${exposed} of the servers have a public address or a key pair"

mapfile -t groups < <(jq -r '[.[].groups[]] | unique | .[]' <<< "$found")
inbound=$(aws ec2 describe-security-group-rules --filters "Name=group-id,Values=$(IFS=,; echo "${groups[*]}")" \
  --query 'length(SecurityGroupRules[?!IsEgress])' --output text) || fail "could not read the security group rules"
echo "Inbound rules in the servers' security groups: ${inbound}"
[ "$inbound" -eq 0 ] || fail "the servers' security groups let something in"

echo
echo "== Systems Manager"
online=0
for _ in $(seq 1 30); do
  online=$(aws ssm describe-instance-information --filters "Key=InstanceIds,Values=$(IFS=,; echo "${instances[*]}")" \
    --query "length(InstanceInformationList[?PingStatus=='Online'])" --output text 2> /dev/null) || online=0
  [ "$online" -eq "${#instances[@]}" ] && break
  sleep 10
done
echo "Online: ${online} of ${#instances[@]}"
[ "$online" -eq "${#instances[@]}" ] || fail "Systems Manager reaches ${online} of ${#instances[@]} servers"

echo
echo "== On the servers"
# Each line the command prints is name=value. sshd -T is asked only for the settings of the config.
remote='echo "python=$(python3 --version 2>&1)"; echo "session_keys=$(cat /root/.ssh/authorized_keys /home/*/.ssh/authorized_keys 2> /dev/null | grep -c ssm-session- || true)"'
settings=$(jq -r 'keys | join("|")' <<< "$expected")
if [ -n "$settings" ]; then
  remote+="; sshd -T 2> /dev/null | grep -Ei '^(${settings}) ' | sed -E 's/^([^ ]+) +/sshd.\\1=/'"
fi

command_id=$(aws ssm send-command --document-name AWS-RunShellScript --instance-ids "${instances[@]}" \
  --comment "linux-ansible check" \
  --parameters "$(jq -n --arg command "$remote" '{commands: [$command]}')" \
  --query Command.CommandId --output text) || fail "could not send the command"

invocations='[]'
for _ in $(seq 1 30); do
  sleep 3
  invocations=$(aws ssm list-command-invocations --command-id "$command_id" --details \
    --query 'CommandInvocations[].{instance:InstanceId,status:Status,output:CommandPlugins[0].Output}' --output json) || continue
  finished=$(jq '[.[] | select(.status | IN("Pending", "InProgress", "Delayed") | not)] | length' <<< "$invocations")
  [ "$finished" -eq "${#instances[@]}" ] && break
done
succeeded=$(jq '[.[] | select(.status == "Success")] | length' <<< "$invocations")
[ "$succeeded" -eq "${#instances[@]}" ] || {
  jq -r '.[] | "  \(.instance)  \(.status)  \((.output // "") | gsub("\\s+"; " "))"' <<< "$invocations" | hide
  fail "the command succeeded on ${succeeded} of ${#instances[@]} servers"
}

wrong=0
for instance in "${instances[@]}"; do
  name=$(jq -r --arg id "$instance" '.[] | select(.id == $id) | .name' <<< "$found")
  output=$(jq -r --arg id "$instance" '.[] | select(.instance == $id) | .output // ""' <<< "$invocations")
  echo "  ${name}"
  python=$(sed -n 's/^python=//p' <<< "$output")
  echo "    ${python:-no answer from python3}"
  [[ "$python" == Python\ 3.* ]] || { echo "    WRONG: python3 did not answer with its version"; wrong=$((wrong + 1)); }

  left=$(sed -n 's/^session_keys=//p' <<< "$output")
  echo "    session keys left in authorized_keys: ${left:-unknown}"
  [ "${left:-unknown}" = "0" ] || { echo "    WRONG: a key of a session is still on the server"; wrong=$((wrong + 1)); }

  while IFS=$'\t' read -r setting value; do
    [ -n "$setting" ] || continue
    actual=$(grep -i "^sshd\.${setting}=" <<< "$output" | head -n 1 | cut -d= -f2- | tr '[:upper:]' '[:lower:]')
    echo "    sshd ${setting}: ${actual:-not set}"
    [ "$actual" = "$value" ] || { echo "    WRONG: the config says ${value}"; wrong=$((wrong + 1)); }
  done < <(jq -r 'to_entries[] | [.key, .value] | @tsv' <<< "$expected")
done
[ "$wrong" -eq 0 ] || fail "${wrong} things on the servers are not as the config says"

echo
echo "== Sessions"
# A session that has just ended is listed a moment longer.
open=0
for _ in $(seq 1 6); do
  open=0
  for instance in "${instances[@]}"; do
    count=$(aws ssm describe-sessions --state Active --filters "key=Target,value=${instance}" --query 'length(Sessions)' --output text) || fail "could not list the sessions"
    open=$((open + count))
  done
  [ "$open" -eq 0 ] && break
  sleep 10
done
echo "Open Session Manager sessions to the servers: ${open}"
[ "$open" -eq 0 ] || fail "${open} sessions to the servers are still open"

echo
echo "All of it holds."
