#!/usr/bin/env bash
# Lists what is left in the AWS account the caller is signed in to: first what is billed while it
# exists, then what a destroyed stack should have taken with it. It only reads. Ids and account
# numbers are not printed, only kinds, names and counts.
#
# Usage: leftovers.sh [region ...]      default: every Region the account has enabled
# Exit:  0 nothing billed is left, 1 something billed is left, 2 a listing could not be read
set -u -o pipefail

regions=("$@")
if [ ${#regions[@]} -eq 0 ] || [ "${regions[0]}" = "all" ]; then
  mapfile -t regions < <(aws ec2 describe-regions --query 'Regions[].RegionName' --output text | tr '\t' '\n' | sort)
fi
[ ${#regions[@]} -gt 0 ] || { echo "No Regions to look at: is the caller signed in?" >&2; exit 2; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# row <file> <billed|free> <label> <aws arguments...>: one line for each thing found.
row() {
  local file=$1 kind=$2 label=$3 out
  shift 3
  if ! out=$(aws --output text "$@" 2>/dev/null); then
    echo "unread|$label" >> "$file"
    return 0
  fi
  out=$(printf '%s\n' "$out" | sed -E '/^[[:space:]]*$/d; s/[0-9]{12}/<account>/g')
  [ -z "$out" ] && return 0
  printf '%s\n' "$out" | while IFS= read -r line; do echo "$kind|$label|$line" >> "$file"; done
}

sweep_region() {
  local r=$1 f="$work/$1"
  : > "$f"
  local name='Tags[?Key==`Name`]|[0].Value'
  row "$f" billed "EC2 instance" --region "$r" ec2 describe-instances --filters Name=instance-state-name,Values=pending,running,stopping,stopped --query "Reservations[].Instances[].[InstanceType,State.Name,$name]"
  row "$f" billed "NAT gateway" --region "$r" ec2 describe-nat-gateways --filter Name=state,Values=pending,available --query "NatGateways[].[State,$name]"
  row "$f" billed "Elastic IP address" --region "$r" ec2 describe-addresses --query "Addresses[].[Domain,$name]"
  row "$f" billed "Load balancer" --region "$r" elbv2 describe-load-balancers --query 'LoadBalancers[].[Type,LoadBalancerName]'
  row "$f" billed "VPN connection" --region "$r" ec2 describe-vpn-connections --filters Name=state,Values=pending,available --query "VpnConnections[].[State,$name]"
  row "$f" billed "VPC endpoint, not a gateway one" --region "$r" ec2 describe-vpc-endpoints --filters Name=vpc-endpoint-type,Values=Interface,GatewayLoadBalancer,Resource,ServiceNetwork --query "VpcEndpoints[].[VpcEndpointType,State,$name]"
  row "$f" billed "Resolver endpoint" --region "$r" route53resolver list-resolver-endpoints --query 'ResolverEndpoints[].[Direction,Status,Name]'
  row "$f" billed "Transit gateway attachment" --region "$r" ec2 describe-transit-gateway-attachments --filters Name=state,Values=initiating,pendingAcceptance,pending,available,modifying --query "TransitGatewayAttachments[].[ResourceType,State,$name]"
  # Counted as billed until a live run has shown what one costs.
  row "$f" billed "Resource gateway" --region "$r" vpc-lattice list-resource-gateways --query 'items[].[status,name]'
  row "$f" billed "EBS volume" --region "$r" ec2 describe-volumes --query 'Volumes[].[VolumeType,Size,State]'
  row "$f" billed "EBS snapshot" --region "$r" ec2 describe-snapshots --owner-ids self --query 'Snapshots[].[VolumeSize,Description]'
  row "$f" billed "AMI" --region "$r" ec2 describe-images --owners self --query 'Images[].[Name]'
  row "$f" billed "Secret" --region "$r" secretsmanager list-secrets --query 'SecretList[].[Name]'
  row "$f" billed "Database" --region "$r" rds describe-db-instances --query 'DBInstances[].[DBInstanceClass,DBInstanceIdentifier]'

  # A key waiting to be deleted is not billed, and AWS's own keys never are.
  local keys key
  if keys=$(aws --output text --region "$r" kms list-keys --query 'Keys[].KeyId' 2>/dev/null); then
    for key in $keys; do
      row "$f" billed "KMS key" --region "$r" kms describe-key --key-id "$key" --query '[KeyMetadata][?KeyManager==`CUSTOMER` && (KeyState==`Enabled` || KeyState==`Disabled`)].[KeyState,Description]'
    done
  else
    echo "unread|KMS key" >> "$f"
  fi

  row "$f" free "Auto scaling group" --region "$r" autoscaling describe-auto-scaling-groups --query 'AutoScalingGroups[].[AutoScalingGroupName,DesiredCapacity]'
  row "$f" free "Launch template" --region "$r" ec2 describe-launch-templates --query 'LaunchTemplates[].[LaunchTemplateName]'
  row "$f" free "Target group" --region "$r" elbv2 describe-target-groups --query 'TargetGroups[].[TargetGroupName]'
  row "$f" free "Lambda function" --region "$r" lambda list-functions --query 'Functions[].[FunctionName,Runtime]'
  row "$f" free "VPC, not the default one" --region "$r" ec2 describe-vpcs --filters Name=is-default,Values=false --query "Vpcs[].[CidrBlock,$name]"
  row "$f" free "Virtual private gateway" --region "$r" ec2 describe-vpn-gateways --filters Name=state,Values=pending,available --query "VpnGateways[].[State,$name]"
  row "$f" free "Customer gateway" --region "$r" ec2 describe-customer-gateways --filters Name=state,Values=pending,available --query "CustomerGateways[].[State,$name]"
  row "$f" free "Gateway endpoint" --region "$r" ec2 describe-vpc-endpoints --filters Name=vpc-endpoint-type,Values=Gateway --query 'VpcEndpoints[].[ServiceName]'
  row "$f" free "Endpoint service" --region "$r" ec2 describe-vpc-endpoint-service-configurations --query "ServiceConfigurations[].[ServiceState,$name]"
  row "$f" free "Resource configuration" --region "$r" vpc-lattice list-resource-configurations --query 'items[].[status,name]'
  row "$f" free "Transit gateway" --region "$r" ec2 describe-transit-gateways --filters Name=state,Values=pending,available,modifying --query "TransitGateways[].[State,$name]"
  row "$f" free "Resolver rule, not one AWS made" --region "$r" route53resolver list-resolver-rules --query 'ResolverRules[?OwnerId!=`Route 53 Resolver`].[RuleType,Name]'
  row "$f" free "Resolver query log configuration" --region "$r" route53resolver list-resolver-query-log-configs --query 'ResolverQueryLogConfigs[].[Status,Name]'
  row "$f" free "Resource share" --region "$r" ram get-resource-shares --resource-owner SELF --resource-share-status ACTIVE --query 'resourceShares[].[name]'
  row "$f" free "Security group, not a default one" --region "$r" ec2 describe-security-groups --query 'SecurityGroups[?GroupName!=`default`].[GroupName]'
  row "$f" free "Network interface" --region "$r" ec2 describe-network-interfaces --query 'NetworkInterfaces[].[InterfaceType,Status,Description]'
  row "$f" free "Flow log" --region "$r" ec2 describe-flow-logs --query 'FlowLogs[].[LogDestinationType,TrafficType]'
  row "$f" free "Log group" --region "$r" logs describe-log-groups --query 'logGroups[].[logGroupName]'
  row "$f" free "Parameter Store value" --region "$r" ssm describe-parameters --query 'Parameters[].[Name]'
  # A queue's address holds the account number, which row() takes out.
  row "$f" free "SQS queue" --region "$r" sqs list-queues --query '(QueueUrls || `[]`)[]'
  row "$f" free "EventBridge rule, not one a service made" --region "$r" events list-rules --query 'Rules[?ManagedBy==null].[Name,State]'
  row "$f" free "Event bus, not the default one" --region "$r" events list-event-buses --query 'EventBuses[?Name!=`default`].[Name]'
  row "$f" free "Event archive" --region "$r" events list-archives --query 'Archives[].[ArchiveName]'
  row "$f" free "EventBridge connection" --region "$r" events list-connections --query 'Connections[].[Name]'
  row "$f" free "API destination" --region "$r" events list-api-destinations --query 'ApiDestinations[].[Name]'
  row "$f" free "Log resource policy" --region "$r" logs describe-resource-policies --query 'resourcePolicies[].[policyName]'
}

for r in "${regions[@]}"; do sweep_region "$r" & done
wait

g="$work/global"
: > "$g"
# A hosted zone is billed for the whole month once it is twelve hours old.
row "$g" billed "Route 53 hosted zone" route53 list-hosted-zones --query 'HostedZones[].[Name,Config.PrivateZone]'
row "$g" billed "Route 53 health check" route53 list-health-checks --query 'HealthChecks[].[HealthCheckConfig.Type]'
row "$g" free "S3 bucket" s3api list-buckets --query 'Buckets[].[Name]'
row "$g" free "IAM role" iam list-roles --query 'Roles[?!starts_with(Path, `/aws-service-role/`) && !starts_with(Path, `/aws-reserved/`)].[RoleName]'
row "$g" free "Instance profile" iam list-instance-profiles --query 'InstanceProfiles[].[InstanceProfileName]'
row "$g" free "IAM user" iam list-users --query 'Users[].[UserName]'
# State bucket names are kept out of the output: they are organisation secrets.
sed -i -E 's/(s3-[a-z0-9]+-[a-z0-9]+-[a-z0-9]+-tfstate)-[a-z0-9]+/\1-<suffix>/' "$g"

billed=0 free=0 unread=0
show() {
  local title=$1 file=$2 kind=$3 lines
  lines=$(grep "^$kind|" "$file" | cut -d'|' -f2- | sed 's/|/: /' | sort)
  [ -z "$lines" ] && return 0
  echo "  $title"
  printf '%s\n' "$lines" | sed 's/^/    /' | tr '\t' ' '
}
for r in "${regions[@]}" global; do
  f="$work/$r"
  b=$(grep -c '^billed|' "$f" || true); n=$(grep -c '^free|' "$f" || true); u=$(grep -c '^unread|' "$f" || true)
  billed=$((billed + b)); free=$((free + n)); unread=$((unread + u))
  [ $((b + n + u)) -eq 0 ] && continue
  echo "== $r"
  show "Billed while it exists:" "$f" billed
  show "No charge, but left behind if no stack is up:" "$f" free
  show "Could not be read:" "$f" unread
done

echo
echo "Regions looked at: ${#regions[@]}. Billed: $billed. No charge: $free. Listings not read: $unread."
[ "$unread" -gt 0 ] && exit 2
[ "$billed" -gt 0 ] && exit 1
exit 0
