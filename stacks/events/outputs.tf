# Names only: an ARN holds the account number, and the plan of a deployment is in a public log.

output "bucket_name" {
  description = "Name of the bucket. What lands in it under incoming/ is told to the objects queue."
  value       = local.bucket_name
}

output "customer_key" {
  description = "Whether the queues are encrypted with a KMS key of the stack's own, and not with the key SQS owns."
  value       = local.customer_key
}

output "function_name" {
  description = "Name of the Lambda function that is handed the event of each new object."
  value       = module.lambda_function.function_names[local.function_name]
}

output "log_group_name" {
  description = "Name of the log group the function writes to."
  value       = module.logs.names[local.function_logs]
}

output "protected" {
  description = "Whether the bucket is kept while it holds objects."
  value       = local.protected
}

output "queue_names" {
  description = "Names of the queues: objects, ticks and undelivered."
  value       = local.queue_names
}

output "rule_names" {
  description = "Names of the rules: objects and ticks."
  value       = local.rule_names
}

output "schedule" {
  description = "How often the rule sends to the ticks queue, as EventBridge takes it."
  value       = "rate(${local.rate})"
}

output "source_account_condition" {
  description = "Whether the queue policies ask for this account as well as for the bucket or the rule."
  value       = local.source_account_condition
}
