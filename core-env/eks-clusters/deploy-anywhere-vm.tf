module "deploy_anywhere_vm" {
  source = "./modules/deploy-anywhere-vm"

  account_id  = data.aws_caller_identity.current.account_id
  vpc_id      = module.vpc.vpc_id
  vpc_cidr    = module.vpc.vpc_cidr_block
  common_tags = var.common_tags
}
