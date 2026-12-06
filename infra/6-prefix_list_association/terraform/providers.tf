/* Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
 SPDX-License-Identifier: MIT-0 */

# --- infra/6-prefix_list_association/terraform/providers.tf ---

terraform {
  required_version = ">= 1.4.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.34.0"
    }
    awscc = {
      source  = "hashicorp/awscc"
      version = ">= 1.111.0"
    }
  }
}

# Oregon provider (aws)
provider "aws" {
  region = var.aws_regions.oregon
  alias  = "awsoregon"
}

# Oregon provider (awscc), for the core network's flow logs
provider "awscc" {
  region = var.aws_regions.oregon
  alias  = "awsccoregon"
}
