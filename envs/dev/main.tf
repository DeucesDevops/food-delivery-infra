terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.95" # the EKS module v20 line supports AWS provider 5.x
    }
  }
}

variable "environment" { type = string }
variable "vpc_cidr" { type = string }
variable "kubernetes_version" { type = string }
variable "admin_role_arns" { type = list(string) }
variable "domain_name" {
  description = "A Route 53 hosted zone you own in this account, e.g. food.example.com. Empty to skip DNS and HTTPS."
  type        = string
  default     = ""
}
variable "db_instance_class" { type = string }
variable "deletion_protection" { type = bool }

locals {
  name = "food-${var.environment}"
}

provider "aws" {
  region = "eu-west-2"
  default_tags {
    tags = { Project = "food-delivery", Environment = var.environment, ManagedBy = "terraform" }
  }
}

provider "aws" {
  alias  = "dr"
  region = "eu-west-1"
  default_tags {
    tags = { Project = "food-delivery", Environment = var.environment, ManagedBy = "terraform", Purpose = "dr" }
  }
}

data "aws_route53_zone" "this" {
  count = var.domain_name == "" ? 0 : 1
  name  = var.domain_name
}

module "dr" {
  source    = "../../modules/dr"
  providers = { aws = aws, aws.dr = aws.dr }
  name      = local.name
  rds_arn   = module.rds.arn
}

module "cluster" {
  source             = "../../modules/cluster"
  name               = local.name
  cidr               = var.vpc_cidr
  kubernetes_version = var.kubernetes_version
  admin_role_arns    = var.admin_role_arns
  hosted_zone_arn    = var.domain_name == "" ? "" : data.aws_route53_zone.this[0].arn
  velero_bucket_arn  = module.dr.velero_bucket_arn
}

module "rds" {
  source                    = "../../modules/rds"
  name                      = local.name
  vpc_id                    = module.cluster.vpc_id
  subnet_ids                = module.cluster.private_subnet_ids
  allowed_security_group_id = module.cluster.node_security_group_id
  instance_class            = var.db_instance_class
  deletion_protection       = var.deletion_protection
}

# One wildcard certificate for every service's hostname.
resource "aws_acm_certificate" "wildcard" {
  count                     = var.domain_name == "" ? 0 : 1
  domain_name               = var.domain_name
  subject_alternative_names = ["*.${var.domain_name}"]
  validation_method         = "DNS"
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "cert_validation" {
  for_each = var.domain_name == "" ? {} : {
    for o in aws_acm_certificate.wildcard[0].domain_validation_options : o.domain_name => o
  }
  zone_id         = data.aws_route53_zone.this[0].zone_id
  name            = each.value.resource_record_name
  type            = each.value.resource_record_type
  records         = [each.value.resource_record_value]
  ttl             = 300
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "wildcard" {
  count                   = var.domain_name == "" ? 0 : 1
  certificate_arn         = aws_acm_certificate.wildcard[0].arn
  validation_record_fqdns = [for r in aws_route53_record.cert_validation : r.fqdn]
}

# These outputs go into the GitOps repo's values files.
output "cluster_name" { value = module.cluster.cluster_name }
output "update_kubeconfig" { value = "aws eks update-kubeconfig --name ${module.cluster.cluster_name} --region eu-west-2" }
output "karpenter_queue_name" { value = module.cluster.karpenter_queue_name }
output "karpenter_node_role_name" { value = module.cluster.karpenter_node_role_name }
output "vpc_id" { value = module.cluster.vpc_id }
output "db_endpoint" { value = module.rds.endpoint }
output "db_master_secret_arn" { value = module.rds.master_secret_arn }
output "velero_bucket" { value = module.dr.velero_bucket }
output "certificate_arn" { value = var.domain_name == "" ? "" : aws_acm_certificate_validation.wildcard[0].certificate_arn }

# For the Crossplane Composition in food-delivery-gitops (platform/crossplane).
output "private_subnet_ids" { value = module.cluster.private_subnet_ids }
output "vpc_cidr" { value = module.cluster.vpc_cidr }
