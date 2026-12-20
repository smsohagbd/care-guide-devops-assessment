output "instance_id" {
  description = "EC2 instance ID (use with SSM: aws ssm start-session --target <id>)"
  value       = aws_instance.app.id
}

output "public_ip" {
  description = "Public IP of the instance"
  value       = aws_instance.app.public_ip
}

output "app_url" {
  description = "Application URL"
  value       = "http://${aws_instance.app.public_ip}:${var.app_port}"
}

output "health_url" {
  description = "Health endpoint for smoke tests"
  value       = "http://${aws_instance.app.public_ip}:${var.app_port}/health"
}

output "log_group" {
  description = "CloudWatch log group receiving container logs"
  value       = aws_cloudwatch_log_group.app.name
}
