/* Copyright Amazon.com, Inc. or its affiliates. All Rights Reserved.
 SPDX-License-Identifier: MIT-0 */

# --- infra/7-attachment_nat/terraform/providers.tf ---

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

# Provider definitions for N. Virginia Region
provider "aws" {
  region = var.aws_regions.nvirginia
  alias  = "awsnvirginia"
}

provider "awscc" {
  region = var.aws_regions.nvirginia
  alias  = "awsccnvirginia"
}

# Provider definitions for Ireland Region
provider "aws" {
  region = var.aws_regions.ireland
  alias  = "awsireland"
}

provider "awscc" {
  region = var.aws_regions.ireland
  alias  = "awsccireland"
}

# Provider definitions for Oregon, AWS Cloud WAN's home Region: the core network's flow logs can only be created there
provider "aws" {
  region = var.aws_regions.oregon
  alias  = "awsoregon"
}

provider "awscc" {
  region = var.aws_regions.oregon
  alias  = "awsccoregon"
}
