output "group_ids" {
  description = "Map of group name to id, or null until IAM Identity Center is enabled."
  value       = one(module.identity_store[*].group_ids)
}

output "identity_center_enabled" {
  description = "Whether an IAM Identity Center instance was found in the region."
  value       = local.identity_center_enabled
}

output "organizational_unit_ids" {
  description = "Map of organizational unit path to id."
  value       = module.ou.ids
}

output "permission_set_arns" {
  description = "Map of permission set name to ARN, or null until IAM Identity Center is enabled."
  value       = one(module.permission_sets[*].arns)
}

output "policy_ids" {
  description = "Map of policy name to id."
  value       = module.policy.ids
}

output "root_id" {
  description = "Id of the organisation's root."
  value       = module.organization.root_id
}
