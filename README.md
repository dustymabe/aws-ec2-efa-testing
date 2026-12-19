# Testing Elastic Fabric Adapter Connections in AWS EC2

This repo is a guide for testing out [Elastic Fabric Adapter](https://aws.amazon.com/hpc/efa/)
connections in AWS EC2. The example here uses [OpenTofu](https://opentofu.org/)
configuration to bring up two instances in EC2 in a way that meets all
the requirements for EFA connections to be established between those
two instances. It does this by putting the instances in a placement
group and also adding necessary rules to the security group to allow
connections between the two machines.


## Bringing up instances

### AWS credentials

```bash
# Add your credentials to the environment.
HISTCONTROL='ignoreboth'
 export AWS_DEFAULT_REGION=us-east-1
 export AWS_ACCESS_KEY_ID=XXXX
 export AWS_SECRET_ACCESS_KEY=YYYYYYYY
```

### TF vars via environment variables

You must set an SSH key to use to connect to the instances. You can
also override the default for AMI and instance type to use for the
testing. Please make sure to choose an AMI and instance type that are
of the same compute architecture (ARM, x86, etc). 

Also make sure you choose an [instance type that is EFA
capable](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/efa.html#efa-instance-types).


- `TF_VAR_sshkey="ssh-rsa ..."`
- `TF_VAR_ami=ami-xxxx`
- `TF_VAR_instance_type='m8gb.16xlarge'`

### Deploying infrastructure and instances

To provision the infrastructure (VPS, Subnets, Security Groups, etc)
and instances, run `tofu`:

```
# To begin using it, run 'init' within this directory.
tofu init
# If you don't intend to make any changes to the code, simply run it:
tofu apply
```

## Running EFA tests

Log in to the first instance (public IPs printed in provisioning
output), install libfabric software and start the `fi_pingpong` server:

```
ssh core@<public_ip_1>

# observe kernel module information 
modinfo efa

# install libfabric fi_pingpong software
sudo bootc usroverlay # for bootc based systems only
sudo dnf install -y --quiet /usr/bin/fi_pingpong

# observe adapter info
fi_info -p efa -t FI_EP_RDM

# start server
/usr/bin/fi_pingpong -p efa
```


Log in to the second instance, install libfabric software and start the
`fi_pingpong` client using the private IP address of the first instance:

```
ssh core@<public_ip_2>

# observe kernel module information 
modinfo efa

# install libfabric fi_pingpong software
sudo bootc usroverlay # for bootc based systems only
sudo dnf install -y --quiet /usr/bin/fi_pingpong

# observe adapter info
fi_info -p efa -t FI_EP_RDM

# start client
/usr/bin/fi_pingpong -p efa
/usr/bin/fi_pingpong -p efa <private_ip_1>
```

If you have a successful connection the output will look like:

```
core@ip-172-31-1-182:~$ /usr/bin/fi_pingpong -p efa 172.31.1.241
bytes   #sent   #ack     total       time     MB/sec    usec/xfer   Mxfers/sec
64      10      =10      1.2k        0.00s      0.30     214.20       0.00
256     10      =10      5k          0.00s     20.65      12.40       0.08
1k      10      =10      20k         0.00s     80.63      12.70       0.08
4k      10      =10      80k         0.00s    304.54      13.45       0.07
```

## Cleaning up

To bring down instances and clean up all resources:

```
tofu destroy
```

## Credits

- [How to Use Elastic Fabric Adapter (EFA) for HPC on EC2](https://oneuptime.com/blog/post/2026-02-12-elastic-fabric-adapter-efa-hpc-ec2/view)
- [AWS docs for testing EFA](https://docs.aws.amazon.com/pcs/latest/userguide/working-with_networking_efa_test-efa.html)
