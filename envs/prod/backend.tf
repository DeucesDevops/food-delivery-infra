terraform {
  backend "s3" {
    bucket       = "tfstate-<PROD_ACCOUNT_ID>-eu-west-2" # landing zone output: state_buckets.prod
    key          = "food-delivery-infra/prod.tfstate"
    region       = "eu-west-2"
    encrypt      = true
    use_lockfile = true
  }
}
