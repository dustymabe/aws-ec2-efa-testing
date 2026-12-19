locals {
 project = "efa_testing"
}

# which ami are we testing?
# change by setting the env var: TF_VAR_ami=ami-xxxx
variable "ami" {
 type    = string
 default = ""
}
# provide a public key for ssh.
# change by setting the env var: TF_VAR_sshkey="ssh-rsa ..."
variable "sshkey" {
 type    = string
 default = ""
}
# provide a instance type
# change by setting the env var: TF_VAR_instance_type="m8gb.."
variable "instance_type" {
 type    = string
 default = "m8gb.16xlarge"
}
check "health_check_inputs" {
  assert {
    condition = alltrue([var.sshkey != ""])
    error_message = "Must set TF_VAR_sshkey in environment"
  }
}

terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75.0"
    }
    http = {
      source  = "hashicorp/http"
      version = "~> 3.6.3"
    }
  }
}

provider "aws" {}
provider "http" {}

data "aws_region" "aws_region" {}

# Gather information about the latest Fedora CoreOS stable release
# since we'll use the CoreOS AMI if no AMI was provided by the user.
data "http" "stream_metadata" {
  url = "https://builds.coreos.fedoraproject.org/streams/stable.json"
  request_headers = {
    Accept = "application/json"
  }
}

# In no TF_VAR_ami set let's lookup a default Fedora CoreOS AMI for
# the ARM architecture in the current AWS region
locals {
  ami = length(var.ami) > 0 ? var.ami : lookup(jsondecode(data.http.stream_metadata.response_body).architectures.aarch64.images.aws.regions, data.aws_region.aws_region.region).image
}

# Find an availability zone where the requested instance type
# is supported.
data "aws_ec2_instance_type_offerings" "selected" {
  location_type = "availability-zone"
  filter {
    name   = "instance-type"
    values = [var.instance_type]
  }
}

# Determine if we already have some resources created then we'll stick
# with the availability zone where we've already been working.
data "aws_subnets" "existing" {
  tags = { Name = "${local.project}-private-subnet" }
}
data "aws_subnet" "selected" {
  count = length(data.aws_subnets.existing.ids) > 0 ? 1 : 0
  tags = { Name = "${local.project}-private-subnet" }
}

# Set the availability zone either based on already existing subnet
# (if it exists) or set it to an az where the instance type is
# supported.
locals {
  availability_zone = can(data.aws_subnet.selected[0]) ? data.aws_subnet.selected[0].availability_zone : data.aws_ec2_instance_type_offerings.selected.locations[0]
}

# Create the SSH Keypair, VPC, Internet Gateway, Subnet, and Route Table
resource "aws_key_pair" "efa_keypair" {
  key_name   = "${local.project}-keypair"
  public_key = var.sshkey
}
resource "aws_vpc" "efa_vpc" {
  cidr_block           = "172.31.0.0/16"
  tags = { Name = "${local.project}-vpc" }
}
resource "aws_internet_gateway" "efa_gw" {
  vpc_id   = aws_vpc.efa_vpc.id
}
resource "aws_subnet" "efa_private_subnets" {
  vpc_id            = aws_vpc.efa_vpc.id
  cidr_block        = "172.31.1.0/24"
  availability_zone = local.availability_zone
  tags = { Name = "${local.project}-private-subnet" }
}
resource "aws_route_table" "efa_internet_route" {
  vpc_id   = aws_vpc.efa_vpc.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.efa_gw.id
  }
  tags = { Name = "${local.project}-ig" }
}
resource "aws_main_route_table_association" "efa_route_association" {
  vpc_id         = aws_vpc.efa_vpc.id
  route_table_id = aws_route_table.efa_internet_route.id
}

# Create the Security Group with the critical self-referential loop rules
resource "aws_security_group" "efa_sg" {
  name        = "efa-testing-sg"
  description = "Allows control plane syncing and internal EFA data plane traffic"
  vpc_id      = aws_vpc.efa_vpc.id
  tags = {
    Name = "${local.project}-security-group"
  }
  ingress {
    description     = "Allow all inbound traffic within security group"
    from_port       = 0
    to_port         = 0
    protocol        = "-1"
    self            = true
  }
  egress {
    description     = "Allow all outbound traffic within security group"
    from_port       = 0
    to_port         = 0
    protocol        = "-1"
    self            = true
  }
  ingress {
    description = "SSH access"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    description = "All outbound IPv4"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Create the mandatory Cluster Placement Group
resource "aws_placement_group" "efa_placement_group" {
  name     = "efa-testing-cluster"
  strategy = "cluster"
  tags = { Name = "${local.project}-placement-group" }
}

# Separate ENI resource required to explicitly flip the "efa" interface type flag
resource "aws_network_interface" "efa_eni" {
  count           = 2
  subnet_id       = aws_subnet.efa_private_subnets.id
  security_groups = [aws_security_group.efa_sg.id]
  interface_type  = "efa"
}

# Launch 2 EFA-Enabled EC2 Instances simultaneously
resource "aws_instance" "efa_test_node" {
  count         = 2
  ami           = local.ami
  key_name      = aws_key_pair.efa_keypair.key_name
  instance_type = var.instance_type
  tags = { Name = "${local.project}-node-${count.index}" }

  # Force the two instances onto the same physical network rack
  placement_group = aws_placement_group.efa_placement_group.name

  # Network Interface block turning on EFA hardware and binding the SG
  primary_network_interface {
    network_interface_id = aws_network_interface.efa_eni[count.index].id
  }
}

# Create/Attach (public) Elastic IP
resource "aws_eip" "efa_elastic_ip" {
  count             = 2
  domain            = "vpc"
  instance = aws_instance.efa_test_node[count.index].id
  depends_on = [aws_instance.efa_test_node]
}

# Output Information for the user to consume. The IPs are so the user
# can immediately connect and run fi_pingpong.
output "availability_zone" {
  value = local.availability_zone
}
output "instance_public_ips" {
  value = aws_eip.efa_elastic_ip[*].public_ip
}
output "instance_private_ips" {
  value = aws_instance.efa_test_node.*.private_ip
}
