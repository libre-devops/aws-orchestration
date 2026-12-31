# A certificate nobody else trusts is fine for a stack that is built to be looked at and destroyed.
check "certificate_is_your_own" {
  assert {
    condition     = !local.self_signed
    error_message = "The listener has a self-signed certificate, and its private key is in the Terraform state. For a service that stays, request a certificate from AWS Certificate Manager and give its id in listener.certificate_id."
  }
}

# One zone that goes takes the whole service with it.
check "fleet_spans_two_zones" {
  assert {
    condition     = local.fleet.min_size >= 2
    error_message = "fleet.min_size is below 2, so the service can be down to one instance in one Availability Zone."
  }
}
