# IAM caps the combined size of a role's inline policies at 10,240
# characters (whitespace excluded). TerraformDeploy has one inline policy,
# TerraformDeployPermissions, shared by every account, and it grows every
# time a service is added (DNS, then load balancing and WAF for the edge
# ALB, which brought it to 9,637: 603 to spare). Going over fails only at
# apply time, so catch it here instead.
#
# Same approach as modules/terraform-deploy-boundary/tests/size.tftest.hcl:
# the real aws provider with fake credentials, because
# aws_iam_policy_document is computed locally. Only the caller-identity
# lookup is overridden, with a 12-digit account ID so the measured length
# matches a real account's.

provider "aws" {
  region                      = "eu-west-2"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

override_data {
  target          = data.aws_caller_identity.read_current_account
  override_during = plan
  values = {
    account_id = "111111111111"
    arn        = "arn:aws:iam::111111111111:root"
    id         = "111111111111"
    user_id    = "AIDAEXAMPLE"
  }
}

run "deploy_policy_fits_iam_inline_limit" {
  command = plan

  variables {
    # The longest account name, since it appears in the policy's ARNs.
    account_name          = "infra_shared_services"
    github_org            = "BernardoJose90"
    github_repo           = "Terraform-platform"
    management_account_id = "145678291484"
    state_bucket_name     = "james-terraform-state-2026"
    state_key_prefix      = "infra_shared_services"
    role_name             = "TerraformDeploy"
  }

  assert {
    condition     = length(replace(data.aws_iam_policy_document.permissions.minified_json, "/\\s/", "")) <= 10240
    error_message = "TerraformDeployPermissions is over IAM's 10,240-character inline policy limit."
  }
}
