#!/usr/bin/env bash
# Asks IAM Access Analyzer what it makes of IAM policies: errors, security warnings, warnings and
# suggestions for each one. It creates nothing and changes nothing. Account numbers in what AWS
# answers are not printed.
#
# Usage: validate-policy.sh <file>       a JSON array of policies, or - for standard input:
#   [{"name": "reader", "document": {"Version": "2012-10-17", "Statement": []}},
#    {"name": "bucket", "type": "RESOURCE_POLICY", "resource_type": "AWS::S3::Bucket", "document": {}}]
# type is IDENTITY_POLICY (the default), RESOURCE_POLICY, SERVICE_CONTROL_POLICY or
# RESOURCE_CONTROL_POLICY. resource_type is for a resource policy that has one of its own, such as
# AWS::S3::Bucket, AWS::KMS::Key or AWS::IAM::AssumeRolePolicyDocument. document is the policy, as
# JSON or as a string of JSON.
# Exit:  0 no errors and no security warnings, 1 some, 2 the input or a call could not be read
set -u -o pipefail

input=${1:--}
if [ "$input" = "-" ]; then
  policies=$(cat)
else
  policies=$(cat -- "$input") || exit 2
fi

count=$(jq 'if type == "array" then length else error("not an array") end' <<< "$policies" 2> /dev/null) || {
  echo "The input must be a JSON array of policies." >&2
  exit 2
}
[ "$count" -gt 0 ] || { echo "The array has no policies in it." >&2; exit 2; }

serious=0
unread=0
for ((i = 0; i < count; i++)); do
  name=$(jq -r --argjson i "$i" '.[$i].name // "policy \($i + 1)"' <<< "$policies")
  type=$(jq -r --argjson i "$i" '.[$i].type // "IDENTITY_POLICY"' <<< "$policies")
  resource_type=$(jq -r --argjson i "$i" '.[$i].resource_type // empty' <<< "$policies")

  if ! document=$(jq -c --argjson i "$i" '.[$i].document | if type == "string" then fromjson else . end | if type == "object" then . else error("not an object") end' <<< "$policies" 2> /dev/null); then
    echo "$name ($type): the document is not a JSON object."
    unread=1
    continue
  fi

  arguments=(accessanalyzer validate-policy --policy-type "$type" --policy-document "$document" --output json)
  [ -n "$resource_type" ] && arguments+=(--validate-policy-resource-type "$resource_type")

  if ! answer=$(aws "${arguments[@]}" 2>&1); then
    echo "$name ($type): the call failed: $(tr '\n' ' ' <<< "$answer" | sed -E 's/[0-9]{12}/<account>/g')"
    unread=1
    continue
  fi

  echo "$name ($type${resource_type:+, $resource_type}): $(jq '.findings | length' <<< "$answer") findings"
  jq -r '.findings[] | "  \(.findingType) \(.issueCode): \(.findingDetails) At: \([.locations[].path | map(.value // .key // (.index | values | tostring) // empty) | join(" > ")] | join("; "))"' <<< "$answer" | sed -E 's/[0-9]{12}/<account>/g'

  found=$(jq '[.findings[] | select(.findingType == "ERROR" or .findingType == "SECURITY_WARNING")] | length' <<< "$answer")
  [ "$found" -gt 0 ] && serious=1
done

[ "$unread" -eq 0 ] || exit 2
exit "$serious"
