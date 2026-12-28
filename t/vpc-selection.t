#!/usr/bin/env perl

use strict;
use warnings;

use App::EC2;
use App::FargateStack;
use App::FargateStack::Init;
use English qw(-no_match_vars);
use JSON;
use Test::More;

# Each VPC has a list of subnets: the kind of route and the zone. "vpce" is a
# route table that has the S3 gateway endpoint.
my ( %vpcs, %fail, @log );

{
  package Local::Logger;

  our $AUTOLOAD;

  sub new  { return bless {}, shift; }
  sub warn { push @log, "warn: $_[1]"; return; }
  sub info { push @log, "info: $_[1]"; return; }
  sub AUTOLOAD { return; }
}

{
  package Local::EC2;

  use parent -norequire, 'App::EC2';

  my $error;

  sub get_logger   { return Local::Logger->new; }
  sub check_result { my ( $self, @args ) = @_; die "$args[1]\n" if $error; return 1; }

  sub _request {
    my ( $self, $operation, $parameters, $query ) = @_;

    $error = $fail{$operation};

    die "$operation denied\n"
      if $error && $operation eq 'DescribeVpcEndpoints';

    return
      if $error;

    my ($filter) = grep { $_->{Name} eq 'vpc-id' } @{ $parameters->{Filters} // [] };
    my @ids = $filter ? @{ $filter->{Values} } : reverse sort keys %vpcs;

    return [ map { { VpcId => $_, IsDefault => $vpcs{$_}->{default}, Tags => [ { Key => 'Name', Value => $vpcs{$_}->{name} } ] } } @ids ]
      if $operation eq 'DescribeVpcs';

    my @result;

    foreach my $id (@ids) {
      my $vpc = $vpcs{$id};
      my $n   = 0;

      if ( $operation eq 'DescribeSubnets' ) {
        push @result, map { { VpcId => $id, SubnetId => "$id-" . $n++, AvailabilityZone => ( split /:/xsm )[1] } } @{ $vpc->{subnets} };
      }
      elsif ( $operation eq 'DescribeRouteTables' ) {
        my %target = ( igw => { GatewayId => 'igw-1' }, nat => { NatGatewayId => 'nat-1' }, dead => { NatGatewayId => 'nat-2', State => 'blackhole' } );

        foreach my $subnet ( @{ $vpc->{subnets} } ) {
          my ($route) = split /:/xsm, $subnet;

          push @result,
            { VpcId        => $id,
              RouteTableId => "$id-$route",
              Associations => [ { SubnetId => "$id-" . $n++ } ],
              Routes       => $target{$route} ? [ { DestinationCidrBlock => '0.0.0.0/0', %{ $target{$route} } } ] : [],
            };
        }
      }
      elsif ( $operation eq 'DescribeVpcEndpoints' ) {
        push @result,
          map { { VpcId => $id, ServiceName => "com.amazonaws.us-east-1.$_", State => 'available', RouteTableIds => $_ eq 's3' ? ["$id-vpce"] : [] } }
          @{ $vpc->{endpoints} // [] };
      }
      else {
        die "unexpected $operation";
      }
    }

    return \@result;
  }
}

my @ALL = qw(ecr.api ecr.dkr logs s3);

my %samples = (
  'vpc-1' => { name => 'sandbox', subnets => [qw(igw:a igw:b nat:a nat:b)] },
  'vpc-2' => { default => 1, subnets => [qw(igw:a igw:b igw:c)] },
  'vpc-3' => { name => 'small',   subnets => [qw(igw:a nat:a)] },
  'vpc-4' => { name => 'backend', subnets => [qw(vpce:a vpce:b)], endpoints => \@ALL },
  'vpc-5' => { name => 'old',     subnets => [qw(vpce:a)], endpoints => [qw(ecr.api ecr.dkr s3)] },
  'vpc-6' => { name => 'broken',  subnets => [qw(dead:a none:b)], endpoints => \@ALL },
  'vpc-7' => { name => 'apart',   subnets => [qw(igw:a igw:b nat:c nat:d)] },
);

########################################################################
sub choose_vpc {
########################################################################
  my (%options) = @_;

  @log = ();

  my $ec2 = eval { Local::EC2->new( region => 'us-east-1', profile => 'sandbox', %options ) };

  return $ec2 ? $ec2->get_vpc_id : $EVAL_ERROR;
}

subtest 'what each VPC can run' => sub {
  %vpcs = %samples;

  my $ec2 = Local::EC2->new( region => 'us-east-1', skip_discovery => 1 );
  my %can_run = map { $_->{vpc_id} => join q{ }, $ec2->vpc_workloads($_) } $ec2->inventory_vpcs;

  is_deeply \%can_run,
    { 'vpc-1' => 'one-shot scheduled daemon http https',
      'vpc-2' => 'one-shot',
      'vpc-3' => 'one-shot scheduled daemon',
      'vpc-4' => 'one-shot scheduled daemon http',
      'vpc-5' => q{},
      'vpc-6' => q{},
      'vpc-7' => 'one-shot scheduled daemon http',
    },
    'by route, endpoint and zone';

  my ($backend) = grep { $_->{vpc_id} eq 'vpc-4' } $ec2->inventory_vpcs;
  is_deeply [ $ec2->vpc_workloads( $backend, ecr_only => 0 ) ], [], 'endpoints do not reach other registries';
};

subtest 'one' => sub {
  %vpcs = %samples{qw(vpc-1 vpc-2 vpc-5)};

  is choose_vpc( workloads => [qw(daemon https)] ), 'vpc-1', 'the only one that can run the stack';
  is "@log", 'info: init-ec2: using VPC [vpc-1] (sandbox), private subnets with a NAT gateway: 2, public subnets: 2', 'no warning';

  is choose_vpc( workloads => ['one-shot'] ), 'vpc-1', 'private subnets are preferred to public ones';

  %vpcs = %samples{qw(vpc-2 vpc-5)};
  is choose_vpc( workloads => ['one-shot'] ), 'vpc-2', 'public subnets are enough for a one-shot task';
  like "@log", qr/warn:.*vpc-2\]\s\(AWS\sdefault\).*only\spublic\ssubnets/xsm, 'with a warning';

  %vpcs = %samples{qw(vpc-4 vpc-2)};
  my $ec2 = Local::EC2->new( region => 'us-east-1', workloads => ['daemon'], ecr_only => 1 );
  is $ec2->get_vpc_id, 'vpc-4', 'endpoints';
  is_deeply $ec2->get_subnets, { private => [qw(vpc-4-0 vpc-4-1)] }, 'saved as private subnets';
};

subtest 'none' => sub {
  %vpcs = %samples{qw(vpc-2 vpc-5)};

  is choose_vpc( workloads => ['https'] ), <<'END_OF_MESSAGE', 'message';
ERROR: no VPC in us-east-1 can run this stack (https).

To see what each VPC is missing, run:

  app-fargatestack --profile sandbox --region us-east-1 check-vpcs

If you know that one will work, set vpc_id and subnets in the configuration
file.
END_OF_MESSAGE

  %vpcs = %samples{qw(vpc-4)};
  like choose_vpc( workloads => ['daemon'], ecr_only => 0 ), qr/no\sVPC/xsm, 'image is not in ECR';
  like choose_vpc( workloads => ['daemon'], no_profile => 1 ) . choose_vpc( workloads => ['https'], no_profile => 1 ),
    qr/app-fargatestack\s--no-profile\s--region/xsm, 'ambient credentials';
};

subtest 'more than one' => sub {
  %vpcs = %samples{qw(vpc-1 vpc-2 vpc-3)};

  is choose_vpc( workloads => ['daemon'] ), <<'END_OF_MESSAGE', 'message';
ERROR: 2 VPCs in us-east-1 can run this stack (daemon):

  [vpc-1] (sandbox)
  [vpc-3] (small)

To compare them, run:

  app-fargatestack --profile sandbox --region us-east-1 check-vpcs

Then set the one to use in the configuration file. For example:

  vpc_id: vpc-1
END_OF_MESSAGE

  is choose_vpc( workloads => ['daemon'], vpc_id => 'vpc-3' ), 'vpc-3', 'vpc_id decides';
  is "@log", q{}, 'nothing to say';
};

subtest 'permissions' => sub {
  %vpcs = %samples{qw(vpc-1)};

  {
    local $fail{DescribeVpcEndpoints} = 1;
    is choose_vpc( workloads => ['https'] ), 'vpc-1', 'endpoints are optional';
  }

  local $fail{DescribeRouteTables} = 1;
  like choose_vpc( workloads => ['https'] ), qr/could\snot\sdescribe\sroute\stables/xsm, 'route tables are not';
};

subtest 'requirements' => sub {
  my $requires = sub {
    my ( $config, @tasks ) = @_;
    my $n = 0;
    my %options = App::FargateStack::Init::_vpc_requirements( { %{$config}, tasks => { map { $n++ => $_ } @tasks } } );
    return join q{ }, @{ $options{workloads} }, $options{ecr_only} ? 'ecr' : 'any';
  };

  my %ecr = ( image => 'app:latest' );

  is $requires->( {}, \%ecr ), 'one-shot ecr', 'task by default';
  is $requires->( {}, { %ecr, type => 'task', schedule => 'rate(1 day)' }, { %ecr, type => 'daemon' } ), 'daemon scheduled ecr', 'two';
  is $requires->( {}, { type => 'https', image => 'rlauer/app:latest' } ), 'https any', 'Docker Hub';
  is $requires->( { alb => { type => 'public' } },  { %ecr, type => 'http' } ),  'https ecr', 'public http service';
  is $requires->( { alb => { type => 'private' } }, { %ecr, type => 'https' } ), 'http ecr',  'private https service';
};

subtest 'check-vpcs' => sub {
  %vpcs = %samples;

  {
    package Local::Stack;

    use parent -norequire, 'App::FargateStack';

    sub get_output { return $_[0]->{format}; }
    sub get_region { return 'us-east-1'; }
    sub get_profile { return 'sandbox'; }
    sub get_no_profile { return; }
    sub fetch_ec2  { my ( undef, %options ) = @_; return Local::EC2->new( region => 'us-east-1', %options ); }
  }

  my $run = sub {
    my ($format) = @_;

    open my $stdout, '>&', \*STDOUT or die $OS_ERROR;
    close STDOUT;
    my $output = q{};
    open STDOUT, '>', \$output or die $OS_ERROR;
    my $rc = App::FargateStack::cmd_check_vpcs( bless { format => $format }, 'Local::Stack' );
    close STDOUT;
    open STDOUT, '>&', $stdout or die $OS_ERROR;

    is $rc, 0, "$format: status";

    return $output;
  };

  my $text = $run->('text');

  my %row = map { ( split /\s*[|]\s*/xsm )[1] => $_ } grep {/vpc-/xsm} split /\n/xsm, $text;

  like $text, qr/VPCs\sin\sus-east-1,\sprofile\ssandbox/xsm, 'where it looked';
  like $row{'vpc-1'}, qr/sandbox\s*[|]\s*2\s*[|]\s*2\s*[|]\s*none\s*[|]\s*all\s*[|]/xsm,                      'all';
  like $row{'vpc-2'}, qr/[(]AWS\sdefault[)]\s*[|]\s*0\s*[|]\s*3\s*[|]\s*none\s*[|]\s*one-shot\s*[|]/xsm,     'one-shot';
  like $row{'vpc-3'}, qr/one-shot,\sscheduled,\sdaemon\s*[|]/xsm,                                          'a list';
  like $row{'vpc-4'}, qr/[|]\s*all\s*[|]\s*one-shot,\sscheduled,\sdaemon,\shttp\s[(]ECR\simages\sonly[)]/xsm, 'endpoints';
  like $row{'vpc-5'}, qr/missing\slogs\s*[|]\s*none\s*[|]/xsm,                                             'what is missing';

  note $text;

  my $json = decode_json( $run->('json') );
  is_deeply $json->[4]->{missing_endpoints}, ['logs'], 'JSON';
  is_deeply $json->[0]->{can_run}, [qw(one-shot scheduled daemon http https)], 'JSON workloads';
};

subtest 'profile' => sub {
  {
    package Local::Profile;

    sub get_no_profile { return $_[0]->{no_profile}; }
    sub log_warn { my ( undef, $format, @args ) = @_; push @log, sprintf $format, @args; return; }
  }

  my $check = sub {
    my ( $profile, $source, $environment, $no_profile ) = @_;

    @log = ();
    local $ENV{AWS_PROFILE} = $environment // q{};
    App::FargateStack::Init::_check_profile( bless( { no_profile => $no_profile }, 'Local::Profile' ), $profile, $source );

    return "@log";
  };

  like $check->( 'default', 'default' ), qr/no\sprofile\swas\sselected,\susing\s\[default\]/xsm, 'nobody chose one';
  like $check->( 'default', 'config', 'sandbox' ), qr/\[default\]\sfrom\sthe\sconfiguration\sfile,\snot\s\[sandbox\]/xsm,
    'AWS_PROFILE is not used';
  is $check->( 'sandbox', 'config', 'sandbox' ), q{}, 'the same one';
  is $check->( 'sandbox', 'config' ),            q{}, 'only in the file';
  is $check->( 'sandbox', 'environment', 'sandbox' ), q{}, 'from the environment';
  is $check->( 'prod', 'command line', 'sandbox' ), q{}, 'from the command line';
  is $check->( 'default', 'default', undef, 1 ), q{}, 'not used with --no-profile';
};

done_testing;

1;
