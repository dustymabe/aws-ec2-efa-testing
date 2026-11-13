locals {
 project = "efa_testing"
}

provider "aws" {
  region = "us-east-1"
}

# Create the VPC
resource "aws_vpc" "efa_vpc" {
  cidr_block           = "172.31.0.0/16"
  tags = { Name = "${local.project}-vpc" }
}

resource "aws_internet_gateway" "efa_gw" {
  vpc_id   = aws_vpc.efa_vpc.id
}

data "aws_availability_zones" "azs" {
  state    = "available"
}

resource "aws_subnet" "efa_private_subnets" {
 vpc_id     = aws_vpc.efa_vpc.id
 cidr_block = "172.31.1.0/24"
 availability_zone = data.aws_availability_zones.azs.names[0]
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

# Security Group with the critical self-referential loop rules
resource "aws_security_group" "efa_sg" {
  name        = "efa-testing-sg"
  description = "Allows control plane syncing and internal EFA data plane traffic"
  vpc_id      = aws_vpc.efa_vpc.id
  tags = {
    Name = "${local.project}-security-group"
  }
  ingress {
    description = "SSH access"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Inbound Rule: Allow all traffic if it originates from within this exact group
resource "aws_vpc_security_group_ingress_rule" "allow_internal_all" {
  security_group_id = aws_security_group.efa_sg.id
  referenced_security_group_id = aws_security_group.efa_sg.id
  ip_protocol       = "-1"
}

## Outbound Rule: Allow ALL traffic out to the internet/VPC
#resource "aws_vpc_security_group_egress_rule" "allow_all_out" {
#  security_group_id = aws_security_group.efa_sg.id
#  cidr_ipv4         = "0.0.0.0/0"
#  ip_protocol       = "-1"
#}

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

resource "aws_eip" "efa_elastic_ip" {
  count             = 2
  domain            = "vpc"
  network_interface = aws_network_interface.efa_eni[count.index].id
}

# Launch 2 EFA-Enabled EC2 Instances simultaneously 
resource "aws_instance" "efa_test_node" {
  count         = 2
  ami           = "ami-05eaad60babb0513f"
  instance_type = "m8gb.16xlarge"
  tags = { Name = "${local.project}-node-${count.index}" }

  # Force the two instances onto the same physical network rack
  placement_group = aws_placement_group.efa_placement_group.name

  # Network Interface block turning on EFA hardware and binding the SG
  primary_network_interface {
    network_interface_id = aws_network_interface.efa_eni[count.index].id
  }

}

# Output IPs so you can immediately connect and run fi_pingpong
output "instance_public_ips" {
  value = aws_instance.efa_test_node.*.public_ip
}
output "instance_private_ips" {
  value = aws_instance.efa_test_node.*.private_ip
}
