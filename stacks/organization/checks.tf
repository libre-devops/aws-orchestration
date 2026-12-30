# Terraform cannot enable IAM Identity Center, so the stack builds everything else and says so.
check "identity_center_enabled" {
  assert {
    condition     = local.identity_center_enabled
    error_message = "IAM Identity Center is not enabled in ${local.region}, so no groups, users or permission sets were built. Enable it in the console as an organisation instance, then apply again."
  }
}

check "somebody_can_sign_in" {
  assert {
    condition     = !local.identity_center_enabled || length(local.users) > 0
    error_message = "There are no users, so nobody can sign in through IAM Identity Center. Put a YAML file in people/: see people.example.yaml."
  }
}
