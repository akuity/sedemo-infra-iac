variable "account_id" {
  description = "AWS account that holds the demo."
  type        = string
}

variable "vpc_id" {
  description = "VPC of the demo instances and the private DNS zone."
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR allowed to reach the app port."
  type        = string
}

variable "common_tags" {
  description = "Tags to be applied to all resources."
  type        = map(string)
}
