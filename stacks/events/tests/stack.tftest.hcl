# The stack with a mocked provider: the committed config, then the fixtures. Nothing here reaches
# AWS. Every run is a plan, with the mocked ids known at plan. The archive provider is the real one:
# it makes a zip file on this machine only.
#
# A warning from a module's check fails a run, and a test can expect only the stack's own checks. The
# bucket module warns about a stack that is not protected, so a made-up output stands in its place
# in the run of the committed config, and every fixture is protected.

mock_provider "aws" {
  override_during = plan

  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_data "aws_region" {
    defaults = {
      region = "eu-west-2"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "111122223333"
    }
  }

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_resource "aws_s3_bucket" {
    defaults = {
      arn = "arn:aws:s3:::s3-ldo-euw2-default-evt-aeb221"
    }
  }

  mock_resource "aws_sqs_queue" {
    defaults = {
      arn = "arn:aws:sqs:eu-west-2:111122223333:mocked"
      url = "https://sqs.eu-west-2.amazonaws.com/111122223333/mocked"
    }
  }

  mock_resource "aws_kms_key" {
    defaults = {
      arn    = "arn:aws:kms:eu-west-2:111122223333:key/00000000-0000-0000-0000-000000000000"
      key_id = "00000000-0000-0000-0000-000000000000"
    }
  }

  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:eu-west-2:111122223333:log-group:/ldo/default/evt/events"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn       = "arn:aws:iam::111122223333:role/mocked"
      unique_id = "AROAEXAMPLEEXAMPLE123"
    }
  }

  mock_resource "aws_lambda_function" {
    defaults = {
      arn     = "arn:aws:lambda:eu-west-2:111122223333:function:lambda-ldo-euw2-default-evt-events"
      version = "1"
    }
  }

  mock_resource "aws_cloudwatch_event_rule" {
    defaults = {
      arn = "arn:aws:events:eu-west-2:111122223333:rule/mocked"
    }
  }
}

# The committed config, which is the defaults: a tick a minute, no key of the stack's own, and the
# account in every queue policy.
run "committed_config" {
  command = plan

  override_module {
    target = module.s3
  }

  assert {
    condition     = terraform_data.settings.input == { protected = false, rate = "1 minute", customer_key = false, source_account_condition = true }
    error_message = "The settings should be the ones in config/events.yaml."
  }

  # The names that scripts/events-check.sh works out. aeb221 is the start of sha256("111122223333").
  assert {
    condition     = output.bucket_name == "s3-ldo-euw2-default-evt-aeb221"
    error_message = "The bucket's name should end in six characters worked out from the account id."
  }

  assert {
    condition     = output.queue_names == { objects = "sqs-ldo-euw2-default-evt-objects", ticks = "sqs-ldo-euw2-default-evt-ticks", undelivered = "sqs-ldo-euw2-default-evt-undelivered" }
    error_message = "The queues should have the stack's own names."
  }

  assert {
    condition     = output.rule_names == { objects = "rule-ldo-euw2-default-evt-objects", ticks = "rule-ldo-euw2-default-evt-ticks" } && sort(keys(module.eventbridge.rule_names)) == tolist(["rule-ldo-euw2-default-evt-objects", "rule-ldo-euw2-default-evt-ticks"])
    error_message = "There should be two rules, with the stack's own names."
  }

  assert {
    condition     = output.function_name == "lambda-ldo-euw2-default-evt-events" && output.log_group_name == "/ldo/default/evt/events"
    error_message = "The function and its log group should have the stack's own names."
  }

  # The queues.
  assert {
    condition     = sort(keys(module.sqs_queue.queues)) == tolist(["sqs-ldo-euw2-default-evt-objects", "sqs-ldo-euw2-default-evt-ticks", "sqs-ldo-euw2-default-evt-undelivered"])
    error_message = "The objects, ticks and undelivered queues should be the three queues of their module."
  }

  assert {
    condition     = alltrue([for name, q in module.sqs_queue.queues : q.dead_letter_name == "${name}-dlq" if !endswith(name, "-undelivered")])
    error_message = "The objects queue and the ticks queue should each have a dead-letter queue."
  }

  assert {
    condition     = module.sqs_queue.queues["sqs-ldo-euw2-default-evt-undelivered"].dead_letter_name == null && module.sqs_queue.queues["sqs-ldo-euw2-default-evt-undelivered"].message_retention_seconds == 1209600
    error_message = "The undelivered queue is a dead-letter queue itself: it should have none of its own, and keep a message for 14 days."
  }

  assert {
    condition     = length(module.kms_key) == 0 && local.key_arn == null && alltrue([for q in values(module.sqs_queue.queues) : q.sqs_managed_sse_enabled && q.kms_master_key_id == null])
    error_message = "By default there should be no KMS key, and the queues encrypted with the key SQS owns."
  }

  # Who may send. source_accounts is null when the module is to write this account's id itself.
  assert {
    condition     = keys(local.senders.objects) == ["ObjectsBucket"] && local.senders.objects.ObjectsBucket.services == ["s3.amazonaws.com"] && local.senders.objects.ObjectsBucket.source_arns == ["arn:aws:s3:::s3-ldo-euw2-default-evt-aeb221"]
    error_message = "S3 alone should send to the objects queue, for the stack's bucket and no other."
  }

  assert {
    condition     = keys(local.senders.ticks) == ["TicksRule"] && local.senders.ticks.TicksRule.services == ["events.amazonaws.com"] && local.senders.ticks.TicksRule.source_arns == ["arn:aws:events:eu-west-2:111122223333:rule/rule-ldo-euw2-default-evt-ticks"]
    error_message = "EventBridge alone should send to the ticks queue, for the rule on a schedule and no other."
  }

  assert {
    condition     = keys(local.senders.undelivered) == ["EveryRule"] && local.senders.undelivered.EveryRule.services == ["events.amazonaws.com"] && sort(local.senders.undelivered.EveryRule.source_arns) == tolist(["arn:aws:events:eu-west-2:111122223333:rule/rule-ldo-euw2-default-evt-objects", "arn:aws:events:eu-west-2:111122223333:rule/rule-ldo-euw2-default-evt-ticks"])
    error_message = "EventBridge alone should send to the undelivered queue, for the stack's two rules and no others."
  }

  assert {
    condition     = alltrue(flatten([for queue in values(local.senders) : [for sender in values(queue) : sender.source_accounts == null]]))
    error_message = "By default every sender should be held to this account."
  }

  # The rules.
  assert {
    condition     = local.rules["rule-ldo-euw2-default-evt-ticks"].schedule_expression == "rate(1 minute)" && output.schedule == "rate(1 minute)"
    error_message = "The ticks rule should run once a minute by default."
  }

  assert {
    condition     = jsondecode(local.rules["rule-ldo-euw2-default-evt-objects"].event_pattern) == { source = ["aws.s3"], detail-type = ["Object Created"], detail = { bucket = { name = ["s3-ldo-euw2-default-evt-aeb221"] } } }
    error_message = "The objects rule should match new objects in the stack's bucket and nothing else."
  }

  assert {
    condition     = sort(keys(module.eventbridge.target_ids)) == tolist(["rule-ldo-euw2-default-evt-objects/function", "rule-ldo-euw2-default-evt-ticks/ticks-queue"])
    error_message = "Each rule should have its one target."
  }

  assert {
    condition     = length(module.eventbridge.targets) == 2 && alltrue([for target in values(module.eventbridge.targets) : target.dead_letter_arn == "arn:aws:sqs:eu-west-2:111122223333:sqs-ldo-euw2-default-evt-undelivered"])
    error_message = "Every target of every rule should have the undelivered queue as its dead-letter queue."
  }

  assert {
    condition     = local.rules["rule-ldo-euw2-default-evt-ticks"].targets.ticks-queue.arn == "arn:aws:sqs:eu-west-2:111122223333:sqs-ldo-euw2-default-evt-ticks"
    error_message = "The ticks rule should send to the ticks queue."
  }

  assert {
    condition     = local.rules["rule-ldo-euw2-default-evt-objects"].targets.function.arn == "arn:aws:lambda:eu-west-2:111122223333:function:lambda-ldo-euw2-default-evt-events" && local.rules["rule-ldo-euw2-default-evt-objects"].targets.function.lambda_permission
    error_message = "The objects rule should invoke the function, and be let in by a permission."
  }

  # The function.
  assert {
    condition     = alltrue([for f in values(module.lambda_function.functions) : f.architectures == tolist(["arm64"]) && f.memory_size == 128 && f.runtime == "python3.14" && length(f.vpc_config) == 0])
    error_message = "The function should be Python on arm64 with the smallest memory and in no VPC."
  }

  assert {
    condition     = alltrue([for g in values(module.logs.log_groups) : g.retention_in_days == 7])
    error_message = "The function's logs should be kept for 7 days."
  }

  assert {
    condition     = module.tags.tags["Application"] == "events"
    error_message = "What the stack builds should be tagged with its name."
  }
}

# protected on its own: the bucket module, planned as it is, has nothing to warn about.
run "stays" {
  command = plan

  variables {
    config_path = "tests/fixtures/valid/stays"
  }

  assert {
    condition     = output.protected && terraform_data.settings.input == { protected = true, rate = "1 minute", customer_key = false, source_account_condition = true }
    error_message = "The fixture is a protected stack with the defaults for everything else."
  }

  assert {
    condition     = module.s3.buckets["s3-ldo-euw2-default-evt-aeb221"].notification_ids == tolist(["incoming"]) && module.s3.buckets["s3-ldo-euw2-default-evt-aeb221"].eventbridge_notifications
    error_message = "The bucket should tell one queue what lands under incoming/, and EventBridge everything."
  }
}

# customer_key on its own: a key, every queue under it, and the policies as before.
run "customer_key" {
  command = plan

  variables {
    config_path = "tests/fixtures/valid/customer-key"
  }

  assert {
    condition     = output.customer_key && keys(module.kms_key[0].arns) == ["kms-ldo-euw2-default-evt-001"]
    error_message = "With customer_key there should be one KMS key."
  }

  # The undelivered queue takes its key from the same place, local.key_arn.
  assert {
    condition     = local.key_arn == module.kms_key[0].arns["kms-ldo-euw2-default-evt-001"] && alltrue([for q in values(module.sqs_queue.queues) : q.kms_master_key_id == local.key_arn])
    error_message = "With customer_key the queues should be encrypted with the stack's key."
  }

  assert {
    condition = {
      for s in jsondecode(module.kms_key[0].kms_keys["kms-ldo-euw2-default-evt-001"].policy).Statement : s.Principal.Service[0] => sort(s.Action) if can(s.Principal.Service)
      } == {
      "events.amazonaws.com" = tolist(["kms:Decrypt", "kms:GenerateDataKey"])
      "s3.amazonaws.com"     = tolist(["kms:Decrypt", "kms:GenerateDataKey"])
    }
    error_message = "The key policy should let EventBridge and S3 use the key, with two actions and no more."
  }

  assert {
    condition     = output.source_account_condition && alltrue(flatten([for queue in values(local.senders) : [for sender in values(queue) : sender.source_accounts == null]]))
    error_message = "customer_key should leave the queue policies as they are."
  }
}

# source_account_condition on its own: the bucket and the rules are named as before, EventBridge is
# no longer asked for the account, S3 still is, and the stack says so.
run "without_account_condition" {
  command = plan

  variables {
    config_path = "tests/fixtures/valid/without-account-condition"
  }

  expect_failures = [check.senders_are_held_to_the_account]

  assert {
    condition     = !output.source_account_condition && alltrue(flatten([for queue in values(local.senders) : [for sender in values(queue) : try(length(sender.source_accounts) == 0, false) if sender.services == ["events.amazonaws.com"]]]))
    error_message = "Without the condition every EventBridge sender should have an empty list of accounts."
  }

  assert {
    condition     = local.senders.objects.ObjectsBucket.services == ["s3.amazonaws.com"] && local.senders.objects.ObjectsBucket.source_accounts == null
    error_message = "S3 should be asked for the account whatever the setting: a bucket's ARN has no account id in it."
  }

  assert {
    condition     = alltrue(flatten([for queue in values(local.senders) : [for sender in values(queue) : length(sender.source_arns) > 0]]))
    error_message = "Without the condition every sender should still name its bucket or its rules."
  }

  assert {
    condition     = length(module.kms_key) == 0
    error_message = "source_account_condition should leave the encryption as it is."
  }
}

# Every key, each with another value than the default.
run "every_key" {
  command = plan

  variables {
    config_path = "tests/fixtures/valid/every-key"
  }

  expect_failures = [check.senders_are_held_to_the_account]

  assert {
    condition     = terraform_data.settings.input == { protected = true, rate = "5 minutes", customer_key = true, source_account_condition = false }
    error_message = "The settings should be the ones in the fixture."
  }

  assert {
    condition     = module.eventbridge.rules["rule-ldo-euw2-default-evt-ticks"].schedule_expression == "rate(5 minutes)"
    error_message = "The rate in the fixture should reach the rule."
  }

  assert {
    condition     = module.tags.tags["Environment"] == "Tst" && module.tags.tags["Service"] == "fixture"
    error_message = "The tags in the fixture should reach the tags module."
  }
}

# What the schema lets through is refused by the plan: EventBridge takes the unit in the singular for
# 1 and in the plural for the others.
run "refuses_one_in_the_plural" {
  command = plan

  variables {
    config_path = "tests/fixtures/refused/one-in-the-plural"
  }

  expect_failures = [terraform_data.settings]
}

run "refuses_five_in_the_singular" {
  command = plan

  variables {
    config_path = "tests/fixtures/refused/five-in-the-singular"
  }

  expect_failures = [terraform_data.settings]
}
