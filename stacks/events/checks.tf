# The ARN of a bucket has no account id in it, so without the condition only the bucket's name says
# whose it is.
check "senders_are_held_to_the_account" {
  assert {
    condition     = local.source_account_condition
    error_message = "queues.source_account_condition is false, so the queue policies name the bucket and the rules but not the account. A bucket's ARN has no account id in it: a bucket of the same name in another account would match."
  }
}
