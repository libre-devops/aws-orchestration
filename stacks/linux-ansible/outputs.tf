# Names and ids only: an ARN holds the account number, and the plan of a deployment is in a public
# log.

output "configured" {
  description = "Whether this apply opened a session and ran the roles."
  value       = var.configure
}

output "logs_bucket_name" {
  description = "Name of the bucket that takes the VPC's flow logs."
  value       = local.logs_bucket
}

output "operator_policy_json" {
  description = "IAM policy, as JSON, with what an identity needs to open the session on these servers and no more, for a deployment role that is not an administrator. It names the account, so it is sensitive: terraform output -raw operator_policy_json."
  value       = module.ssm_session.operator_policy_json
  sensitive   = true
}

output "protected" {
  description = "Whether the stack is one that stays: EC2 refuses to terminate the servers, and the log bucket is kept while it holds logs."
  value       = local.protected
}

output "roles" {
  description = "The roles a configuring apply runs on every server, in order, each with its version."
  value       = [for role in concat([local.python_role], local.roles) : role.version == null ? role.name : "${role.name} ${role.version}"]
}

output "servers" {
  description = "Map of server name to its instance: name, id, operating system image, the user Ansible signs in as and how the session's key reaches it."
  value = {
    for name, server in local.servers : name => {
      name         = local.server_names[name]
      id           = module.ec2_instance.ids[local.server_names[name]]
      image        = module.ami.names[name]
      user         = module.ami.default_users[name]
      key_delivery = server.key_delivery
      zone         = local.zones[server.zone == "b" ? 1 : 0]
    }
  }
}

output "session_close_script" {
  description = "Path to the session's close script, for an always() step of a pipeline: <session_close_script> <session_working_directory>."
  value       = module.ssm_session.close_script
}

output "session_working_directory" {
  description = "The session's working directory."
  value       = module.ssm_session.working_directory
}

output "vpc_name" {
  description = "Name of the VPC."
  value       = local.vpc_name
}
