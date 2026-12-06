/* Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
 SPDX-License-Identifier: MIT-0 */

# --- infra/2-inspection/terraform/main.tf ---

# ---------- AWS CLOUD WAN ----------
# Global Network
resource "awscc_networkmanager_global_network" "global_network" {
  provider = awscc.awsccnvirginia

  description = "Global Network - ${var.identifier}"

  tags = [{
    key   = "Name"
    value = "global-network-${var.identifier}"
  }]
}

# Core Network
resource "awscc_networkmanager_core_network" "core_network" {
  provider = awscc.awsccnvirginia

  global_network_id = awscc_networkmanager_global_network.global_network.id
  description       = "Core Network - ${var.identifier}"
  policy_document   = file(var.policy_document)

  tags = [{
    key   = "Name"
    value = "core-network-${var.identifier}"
  }]
}

# ---------- CLOUD WAN FLOW LOGS ----------
# Flow logs on the whole core network: one subscription covers every attachment, in every Region, including the ones created later.

resource "aws_cloudwatch_log_group" "corenetwork_loggroup" {
  #checkov:skip=CKV_AWS_158:CloudWatch Logs encrypts log data at rest by default; a customer-managed KMS key is out of scope for a demo.
  #checkov:skip=CKV_AWS_338:Seven days is enough to test a pattern, and keeps the cost of a forgotten deployment down.
  provider = aws.awsoregon

  name              = "/aws/cloudwan/flow-logs/${var.identifier}"
  retention_in_days = 7
}

resource "awscc_ec2_flow_log" "corenetwork_flowlog" {
  provider = awscc.awsccoregon

  resource_type               = "CoreNetwork"
  resource_id                 = awscc_networkmanager_core_network.core_network.core_network_id
  log_destination_type        = "cloud-watch-logs"
  log_group_name              = aws_cloudwatch_log_group.corenetwork_loggroup.name
  deliver_logs_permission_arn = aws_iam_role.flow_logs_role.arn
  max_aggregation_interval    = 60

  tags = [{
    key   = "Name"
    value = "flow-logs-${var.identifier}"
  }]

  depends_on = [
    aws_iam_role_policy.flow_logs_policy,
    module.nvirginia_spoke_vpcs,
    module.nvirginia_inspection_vpc,
    module.ireland_spoke_vpcs,
    module.ireland_inspection_vpc,
  ]
}

# ---------- RESOURCES IN N. VIRGINIA ----------
# Spoke VPCs - definition in variables.tf
module "nvirginia_spoke_vpcs" {
  for_each  = var.nvirginia_spoke_vpcs
  source    = "aws-ia/vpc/aws"
  version   = "= 4.7.3"
  providers = { aws = aws.awsnvirginia }

  name       = "${each.key}-${var.aws_regions.nvirginia}-${var.identifier}"
  cidr_block = each.value.cidr_block
  az_count   = each.value.number_azs

  core_network = {
    id  = awscc_networkmanager_core_network.core_network.core_network_id
    arn = awscc_networkmanager_core_network.core_network.core_network_arn
  }
  core_network_routes = {
    workload = "0.0.0.0/0"
  }

  subnets = {
    endpoints = { netmask = each.value.endpoint_subnet_netmask }
    workload  = { netmask = each.value.workload_subnet_netmask }
    core_network = {
      netmask            = each.value.cnetwork_subnet_netmask
      require_acceptance = false

      tags = { domain = each.value.segment }
    }
  }
}

# Inspection VPC + AWS Network Firewall
module "nvirginia_inspection_vpc" {
  source    = "aws-ia/cloudwan/aws"
  version   = "= 3.4.0"
  providers = { aws = aws.awsnvirginia }

  core_network_arn = awscc_networkmanager_core_network.core_network.core_network_arn

  ipv4_network_definition = "10.0.0.0/8"
  central_vpcs = {
    inspection = {
      type       = "egress_with_inspection"
      name       = "inspection-${var.aws_regions.nvirginia}-${var.identifier}"
      cidr_block = var.nvirginia_inspection_vpc.cidr_block
      az_count   = var.nvirginia_inspection_vpc.number_azs

      subnets = {
        public    = { netmask = var.nvirginia_inspection_vpc.public_subnet_netmask }
        endpoints = { netmask = var.nvirginia_inspection_vpc.inspection_subnet_netmask }
        core_network = {
          netmask = var.nvirginia_inspection_vpc.cnetwork_subnet_netmask

          tags = { inspection = "true" }
        }
      }
    }
  }

  aws_network_firewall = {
    inspection = {
      name        = "anfw-${var.aws_regions.nvirginia}-${var.identifier}"
      description = "AWS Network Firewall - ${var.aws_regions.nvirginia}"
      policy_arn  = module.nvirginia_anfw_policy.policy_arn
    }
  }
}

# AWS Network Firewall policy
module "nvirginia_anfw_policy" {
  source    = "../../tf_modules/firewall_policy"
  providers = { aws = aws.awsnvirginia }

  identifier = var.identifier
}

# EC2 instances (in the spoke VPCs) and an EC2 Instance Connect endpoint
module "nvirginia_compute" {
  for_each  = module.nvirginia_spoke_vpcs
  source    = "../../tf_modules/compute"
  providers = { aws = aws.awsnvirginia }

  identifier      = var.identifier
  vpc_name        = "${each.key}-${var.aws_regions.nvirginia}"
  vpc             = each.value
  vpc_information = var.nvirginia_spoke_vpcs[each.key]
}

# ---------- RESOURCES IN IRELAND ----------
# Spoke VPCs - definition in variables.tf
module "ireland_spoke_vpcs" {
  for_each  = var.ireland_spoke_vpcs
  source    = "aws-ia/vpc/aws"
  version   = "= 4.7.3"
  providers = { aws = aws.awsireland }

  name       = "${each.key}-${var.aws_regions.ireland}-${var.identifier}"
  cidr_block = each.value.cidr_block
  az_count   = each.value.number_azs

  core_network = {
    id  = awscc_networkmanager_core_network.core_network.core_network_id
    arn = awscc_networkmanager_core_network.core_network.core_network_arn
  }
  core_network_routes = {
    workload = "0.0.0.0/0"
  }

  subnets = {
    endpoints = { netmask = each.value.endpoint_subnet_netmask }
    workload  = { netmask = each.value.workload_subnet_netmask }
    core_network = {
      netmask            = each.value.cnetwork_subnet_netmask
      require_acceptance = false

      tags = { domain = each.value.segment }
    }
  }
}

# Inspection VPC + AWS Network Firewall
module "ireland_inspection_vpc" {
  source    = "aws-ia/cloudwan/aws"
  version   = "= 3.4.0"
  providers = { aws = aws.awsireland }

  core_network_arn = awscc_networkmanager_core_network.core_network.core_network_arn

  ipv4_network_definition = "10.0.0.0/8"
  central_vpcs = {
    inspection = {
      type       = "egress_with_inspection"
      name       = "inspection-${var.aws_regions.ireland}-${var.identifier}"
      cidr_block = var.ireland_inspection_vpc.cidr_block
      az_count   = var.ireland_inspection_vpc.number_azs

      subnets = {
        public    = { netmask = var.ireland_inspection_vpc.public_subnet_netmask }
        endpoints = { netmask = var.ireland_inspection_vpc.inspection_subnet_netmask }
        core_network = {
          netmask = var.ireland_inspection_vpc.cnetwork_subnet_netmask

          tags = { inspection = "true" }
        }
      }
    }
  }

  aws_network_firewall = {
    inspection = {
      name        = "anfw-${var.aws_regions.ireland}-${var.identifier}"
      description = "AWS Network Firewall - ${var.aws_regions.ireland}"
      policy_arn  = module.ireland_anfw_policy.policy_arn
    }
  }
}

# AWS Network Firewall policy
module "ireland_anfw_policy" {
  source    = "../../tf_modules/firewall_policy"
  providers = { aws = aws.awsireland }

  identifier = var.identifier
}

# EC2 instances (in the spoke VPCs) and an EC2 Instance Connect endpoint
module "ireland_compute" {
  for_each  = module.ireland_spoke_vpcs
  source    = "../../tf_modules/compute"
  providers = { aws = aws.awsireland }

  identifier      = var.identifier
  vpc_name        = "${each.key}-${var.aws_regions.ireland}"
  vpc             = each.value
  vpc_information = var.ireland_spoke_vpcs[each.key]
}
