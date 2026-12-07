# IAM caps ALL of a role's inline policies at 10,240 characters COMBINED
# (whitespace excluded), not each policy on its own. TerraformDeploy's
# inline policies are:
#
#   TerraformDeployPermissions  — this module, in every account  ~8,076
#   SSOIdentityCenterAccess     — security only (iam-supplemental.tf) 1,390
#   EdgeIngressAccess           — network only (iam-supplemental.tf)  1,234
#
# #430 measured only this module's policy (9,637, "fits") and missed
# security's second policy: 9,600 + 1,390 went over the limit and
# security's apply failed. So this test holds this module's policy to a
# budget that leaves room for the largest per-account extra policy:
#
#   10,240 limit − 1,500 reserved for per-account policies = 8,740
#
# If an account's extra policy ever grows past 1,500, lower this budget to
# match. If this module's policy needs to grow past the budget, move
# statements only one account needs into that account's
# iam-supplemental.tf instead.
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

run "deploy_policy_leaves_room_for_account_policies" {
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
    condition     = length(replace(data.aws_iam_policy_document.permissions.minified_json, "/\\s/", "")) <= 8740
    error_message = "TerraformDeployPermissions is over its 8,740-character budget (10,240 combined inline limit minus 1,500 reserved for per-account policies such as security's SSOIdentityCenterAccess). See this file's header."
  }
}
