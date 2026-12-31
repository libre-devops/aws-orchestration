# The ARN of a bucket has no account id in it, so without the condition only the bucket's name says
# whose it is.
check "senders_are_held_to_the_account" {
  assert {
    condition     = local.source_account_condition
    error_message = "queues.source_account_condition is false, so the queue policies hold EventBridge to the stack's rules (aws:SourceArn) and do not ask for the account as well (aws:SourceAccount). It is a setting for finding out what EventBridge sends, not one to keep."
  }
}
