# What happens in an account, told to queues and to a function. A bucket tells a queue of every new
# object under incoming/. One EventBridge rule sends to a second queue on a schedule, and another
# hands the event of each new object to a Lambda function. An event that a rule could not deliver
# goes to a third queue.

data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

locals {
  region = lookup(var.regions, var.loc, "eu-west-2")

  config_path  = abspath(var.config_path)
  config_files = [for f in fileset(local.config_path, "**/*.{yaml,yml}") : yamldecode(file("${local.config_path}/${f}"))]

  # Every file's keys, gathered into one map for each section. The same key in two files fails the
  # plan, where merge() would quietly keep the last.
  config = {
    for section in ["tags", "stack", "schedule", "queues"] : section => {
      for entry in flatten([
        for f in local.config_files : [for key, value in try(f[section], {}) : { key = key, value = value }]
      ]) : entry.key => entry.value
    }
  }

  # What the YAML leaves out.
  protected                = try(local.config.stack.protected, false)
  rate                     = try(local.config.schedule.rate, "1 minute")
  customer_key             = try(local.config.queues.customer_key, false)
  source_account_condition = try(local.config.queues.source_account_condition, true)

  # Everything the stack names has "evt" in its name, so it never meets another stack or a module's
  # own test in the same account. A bucket's name is shared by every AWS account, so it ends in six
  # characters worked out from this account's id.
  stem          = "${var.short}-${var.loc}-${terraform.workspace}-evt"
  bucket_name   = "s3-${local.stem}-${substr(sha256(data.aws_caller_identity.current.account_id), 0, 6)}"
  function_name = "lambda-${local.stem}-events"
  key_name      = "kms-${local.stem}-001"

  queue_names = {
    objects     = "sqs-${local.stem}-objects"
    ticks       = "sqs-${local.stem}-ticks"
    undelivered = "sqs-${local.stem}-undelivered"
  }

  rule_names = {
    objects = "rule-${local.stem}-objects"
    ticks   = "rule-${local.stem}-ticks"
  }

  function_role = "role-${var.short}-${terraform.workspace}-evt-events"
  function_logs = "/${var.short}/${terraform.workspace}/evt/events"

  # Written from their names: the bucket and the rules take a queue's ARN, and Terraform cannot order
  # two modules that each wait for an output of the other.
  bucket_arn = "arn:${data.aws_partition.current.partition}:s3:::${local.bucket_name}"
  rule_arns  = { for rule, name in local.rule_names : rule => "arn:${data.aws_partition.current.partition}:events:${local.region}:${data.aws_caller_identity.current.account_id}:rule/${name}" }

  # Who may send to each queue: one service, for one bucket or for the stack's own rules. The module
  # writes the account into the policy when source_accounts is null, and leaves it out when it is [].
  source_accounts = local.source_account_condition ? null : []
  senders = {
    objects = {
      ObjectsBucket = { services = ["s3.amazonaws.com"], source_arns = [local.bucket_arn], source_accounts = local.source_accounts }
    }
    ticks = {
      TicksRule = { services = ["events.amazonaws.com"], source_arns = [local.rule_arns.ticks], source_accounts = local.source_accounts }
    }
    undelivered = {
      EveryRule = { services = ["events.amazonaws.com"], source_arns = values(local.rule_arns), source_accounts = local.source_accounts }
    }
  }

  # Null without a key of the stack's own, and SQS then encrypts with the key it owns.
  key_arn = one(module.kms_key[*].arns[local.key_name])
}

# The settings as the stack reads them, so that a plan shows what the YAML came to, and a value
# that no module would refuse stops the plan here.
resource "terraform_data" "settings" {
  input = {
    protected                = local.protected
    rate                     = local.rate
    customer_key             = local.customer_key
    source_account_condition = local.source_account_condition
  }

  lifecycle {
    precondition {
      condition     = can(regex("^(1 (minute|hour|day)|([2-9]|[1-9][0-9]+) (minutes|hours|days))$", local.rate))
      error_message = "schedule.rate is a whole number and a unit, in the singular for 1 and in the plural for the others: 1 minute, 5 minutes, 1 hour, 12 hours, 1 day, 7 days."
    }
  }
}

module "tags" {
  source  = "libre-devops/tags/aws"
  version = "~> 6.0"

  # Left out of the YAML, the environment is the Terraform workspace.
  environment = try(local.config.tags.environment, null)
  cost_centre = try(local.config.tags.cost_centre, "platform")
  owner       = try(local.config.tags.owner, "platform")

  deployed_branch = var.deployed_branch
  deployed_repo   = var.deployed_repo

  # A tag that changes at every plan would show everything as changed each time.
  include_timestamp_tags = false

  additional_tags = merge(
    { Application = "events", ManagedBy = "Terraform" },
    try(local.config.tags.additional_tags, {}),
  )
}

# Only with queues.customer_key. The key policy lets the two services that send to the queues use the
# key, and leaves everybody else to IAM.
module "kms_key" {
  count = local.customer_key ? 1 : 0

  source  = "libre-devops/kms-key/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  kms_keys = {
    (local.key_name) = {
      description = "Messages of the queues of ${local.stem}."

      policy_statements = [
        {
          sid        = "EventBridgeSendsToQueues"
          actions    = ["kms:GenerateDataKey", "kms:Decrypt"]
          principals = [{ type = "Service", identifiers = ["events.amazonaws.com"] }]
        },
        {
          sid        = "S3SendsToQueues"
          actions    = ["kms:GenerateDataKey", "kms:Decrypt"]
          principals = [{ type = "Service", identifiers = ["s3.amazonaws.com"] }]
        },
      ]
    }
  }
}

# The dead-letter queue of every rule target. It has none of its own, which the module warns about,
# so it is a call by itself: the tests replace this one and plan the other queues as they are. A
# message stays for 14 days, the longest SQS allows, so that there is time to look.
module "undelivered_queue" {
  source  = "libre-devops/sqs-queue/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  queues = {
    (local.queue_names.undelivered) = {
      kms_master_key_id         = local.key_arn
      senders                   = local.senders.undelivered
      message_retention_seconds = 1209600
      dead_letter               = { enabled = false }
    }
  }
}

# The objects queue is told which files have landed, and whoever reads the files polls it. The ticks
# queue has something new in it as often as the schedule says.
module "sqs_queue" {
  source  = "libre-devops/sqs-queue/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  queues = {
    for queue in ["objects", "ticks"] : local.queue_names[queue] => {
      kms_master_key_id = local.key_arn
      senders           = local.senders[queue]
    }
  }
}

# Tells the objects queue of what lands under incoming/, and EventBridge of everything. S3 sends a
# test message when this is saved, so the queue and its policy are made first: the module's arns
# output waits for both. A stack that is not protected is destroyed with the objects in its bucket.
module "s3" {
  source  = "libre-devops/s3-bucket/aws"
  version = "~> 6.1"

  region = local.region
  tags   = module.tags.tags

  buckets = {
    (local.bucket_name) = {
      force_destroy = !local.protected

      notifications = {
        eventbridge = true

        queues = {
          incoming = {
            queue_arn     = module.sqs_queue.arns[local.queue_names.objects]
            filter_prefix = "incoming/"
          }
        }
      }
    }
  }
}

module "logs" {
  source  = "libre-devops/cloudwatch-log-group/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  log_groups = {
    (local.function_logs) = { retention_in_days = 7 }
  }
}

# The function writes to its own log group and can do nothing else.
module "iam_role" {
  source  = "libre-devops/iam-role/aws"
  version = "~> 6.0"

  tags = module.tags.tags

  roles = {
    (local.function_role) = {
      description = "Execution role of ${local.function_name}."
      trust       = { services = ["lambda.amazonaws.com"] }

      inline_policies = {
        write-logs = {
          statements = {
            WriteToTheLogGroup = {
              actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
              resources = [module.logs.arns_with_wildcard[local.function_logs]]
            }
          }
        }
      }
    }
  }
}

# The function is one file of Python with nothing to install.
data "archive_file" "handler" {
  type        = "zip"
  source_file = "${path.module}/files/handler.py"
  output_path = "${path.module}/.build/handler.zip"
}

# Writes one line of JSON for each event it is given. arm64 and 128 MB, the smallest there is, are the
# module's defaults.
module "lambda_function" {
  source  = "libre-devops/lambda-function/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  functions = {
    (local.function_name) = {
      description    = "Writes down each event that EventBridge hands it."
      role_arn       = module.iam_role.arns[local.function_role]
      filename       = data.archive_file.handler.output_path
      runtime        = "python3.14"
      handler        = "handler.handler"
      logging_config = { log_group = module.logs.names[local.function_logs] }
    }
  }
}

locals {
  rules = {
    (local.rule_names.ticks) = {
      description         = "Sends to the ticks queue every ${local.rate}."
      schedule_expression = "rate(${local.rate})"

      targets = {
        ticks-queue = {
          arn                = module.sqs_queue.arns[local.queue_names.ticks]
          dead_letter_config = { arn = module.undelivered_queue.arns[local.queue_names.undelivered] }
        }
      }
    }

    (local.rule_names.objects) = {
      description = "Hands the event of each new object in the bucket to the function."
      event_pattern = jsonencode({
        source      = ["aws.s3"]
        detail-type = ["Object Created"]
        detail      = { bucket = { name = [local.bucket_name] } }
      })

      targets = {
        function = {
          arn                = module.lambda_function.arns[local.function_name]
          lambda_permission  = true
          dead_letter_config = { arn = module.undelivered_queue.arns[local.queue_names.undelivered] }
        }
      }
    }
  }
}

# On the default bus, where the events of AWS services arrive.
module "eventbridge" {
  source  = "libre-devops/eventbridge/aws"
  version = "~> 6.0"

  region = local.region
  tags   = module.tags.tags

  rules = local.rules
}
