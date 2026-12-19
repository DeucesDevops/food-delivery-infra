environment         = "prod"
vpc_cidr            = "10.50.0.0/16"
kubernetes_version  = "1.34" # check the newest version EKS supports and use that
db_instance_class   = "db.t4g.small"
deletion_protection = true
# domain_name       = "food.example.com"
admin_role_arns = [
  # Your SSO Admin role in the prod account, WITHOUT the path, e.g.
  # "arn:aws:iam::111111111111:role/AWSReservedSSO_Admin_0123456789abcdef",
]
