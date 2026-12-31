# Names only: an ARN holds the account number, and the plan of a deployment is in a public log.

output "autoscaling_group_name" {
  description = "Name of the Auto Scaling group."
  value       = module.autoscaling_group.names[local.asg_name]
}

output "certificate" {
  description = "Whether the listener's certificate is the stack's own self-signed one or yours."
  value       = local.self_signed ? "self-signed" : "your own"
}

output "egress" {
  description = "How the instances reach AWS: endpoints or nat."
  value       = local.network.egress
}

output "fleet_image_name" {
  description = "Name of the image the instances start from."
  value       = module.ami.names["fleet"]
}

output "greeting_parameter_name" {
  description = "Name of the parameter that holds what the page says."
  value       = local.greeting_parameter
}

output "load_balancer_dns_name" {
  description = "DNS name of the load balancer, which answers inside the VPC only."
  value       = module.lb.dns_names[local.alb_name]
}

output "logs_bucket_name" {
  description = "Name of the bucket that takes the VPC's flow logs and the load balancer's access logs."
  value       = local.logs_bucket
}

output "probe_function_name" {
  description = "Name of the Lambda function that asks the load balancer for the page."
  value       = module.lambda_function.function_names[local.probe_name]
}

output "protected" {
  description = "Whether the stack is protected from a destroy."
  value       = local.protected
}

output "server_name" {
  description = "The name the certificate is for, which a request to the load balancer asks for."
  value       = local.server_name
}
