/* Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
 SPDX-License-Identifier: MIT-0 */

# --- infra/6-prefix_list_association/terraform/iam.tf ---

data "aws_partition" "current" {
  provider = aws.awsoregon
}

data "aws_caller_identity" "current" {
  provider = aws.awsoregon
}

# ---------- CLOUD WAN FLOW LOGS ----------
resource "aws_iam_role" "flow_logs_role" {
  provider = aws.awsoregon

  name_prefix        = "flow-logs-${var.identifier}-"
  assume_role_policy = data.aws_iam_policy_document.flow_logs_trust.json
}

# Role the flow logs service assumes to write to the log group. The conditions stop it being used on behalf of another account's flow logs.
data "aws_iam_policy_document" "flow_logs_trust" {
  provider = aws.awsoregon

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["vpc-flow-logs.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:${data.aws_partition.current.partition}:ec2:${var.aws_regions.oregon}:${data.aws_caller_identity.current.account_id}:vpc-flow-log/*"]
    }
  }
}

resource "aws_iam_role_policy" "flow_logs_policy" {
  provider = aws.awsoregon

  name   = "publish-flow-logs"
  role   = aws_iam_role.flow_logs_role.id
  policy = data.aws_iam_policy_document.flow_logs_publish.json
}

data "aws_iam_policy_document" "flow_logs_publish" {
  provider = aws.awsoregon

  # The streams are what gets written, so the resource is every stream in the group (":*"), not the group itself.
  statement {
    effect    = "Allow"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
    resources = ["${aws_cloudwatch_log_group.corenetwork_loggroup.arn}:*"]
  }

  statement {
    effect    = "Allow"
    actions   = ["logs:DescribeLogGroups"]
    resources = ["*"]
  }
}
