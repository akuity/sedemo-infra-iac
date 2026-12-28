module "custodian_irsa" {
  source = "./modules/custodian-irsa"

  cluster_name      = var.primary_cluster_name
  account_id        = data.aws_caller_identity.current.account_id
  oidc_provider_arn = module.eks.oidc_provider_arn
  oidc_provider     = module.eks.oidc_provider
  common_tags       = var.common_tags
}

output "custodian_role_arn" {
  # referenced by the custodian ServiceAccount in sedemo-platform
  value = module.custodian_irsa.role_arn
}
