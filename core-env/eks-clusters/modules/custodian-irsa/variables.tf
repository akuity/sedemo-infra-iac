variable "cluster_name" {
  description = "Cluster that runs the job; prefix of the role and policy names."
  type        = string
}

variable "account_id" {
  description = "AWS account that holds the demo instances."
  type        = string
}

variable "oidc_provider_arn" {
  description = "ARN of the cluster's OIDC provider."
  type        = string
}

variable "oidc_provider" {
  description = "Issuer of the cluster's OIDC provider, without https://."
  type        = string
}

variable "common_tags" {
  description = "Tags to be applied to all resources."
  type        = map(string)
}

variable "region" {
  description = "Region of the demo instances."
  type        = string
  default     = "us-west-2"
}

variable "namespace" {
  description = "Namespace of the job's service account."
  type        = string
  default     = "custodian"
}

variable "service_account" {
  description = "Service account that may assume the role."
  type        = string
  default     = "custodian"
}

variable "demo_tag_value" {
  description = "Value of the demo tag on the instances that the job may stop."
  type        = string
  default     = "deploy-anywhere-vm"
}
