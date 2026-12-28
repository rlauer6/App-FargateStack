#!/usr/bin/env perl

use strict;
use warnings;

use App::EC2;
use App::FargateStack::Init;
use English qw(-no_match_vars);
use Test::More;

# What each VPC has: name, internet gateway, NAT gateway, and the kind of
# default route that each subnet has
my %vpcs;
my %fail;
my @warnings;

{
  package Local::Logger;

  our $AUTOLOAD;

  sub new { return bless {}, shift; }
  sub warn { push @warnings, $_[1]; return; }
  sub AUTOLOAD { return; }
}

{
  package Local::EC2;

  use parent -norequire, 'App::EC2';

  sub get_logger   { return Local::Logger->new; }
  sub check_result { return 1; }

  sub _request {
    my ( $self, $operation, $parameters, $query ) = @_;

    die "$operation denied\n"
      if $fail{$operation};

    my ($filter) = grep { $_->{Name} eq 'vpc-id' } @{ $parameters->{Filters} // $parameters->{Filter} // [] };
    my $id       = $filter ? $filter->{Values}->[0] : undef;
    my $vpc      = $id     ? $vpcs{$id}             : undef;

    return [ map { { Attachments => [ { VpcId => $_ } ] } } grep { $vpcs{$_}->{igw} } sort keys %vpcs ]
      if $operation eq 'DescribeInternetGateways';

    return $vpc->{nat} ? [ { VpcId => $id, State => 'available' } ] : []
      if $operation eq 'DescribeNatGateways';

    return [ map { { VpcId => $_, IsDefault => $vpcs{$_}->{default}, Tags => [ { Key => 'Name', Value => $vpcs{$_}->{name} } ] } } sort keys %vpcs ]
      if $operation eq 'DescribeVpcs';

    my @routes = @{ $vpc->{routes} // [] };

    return [ map { { SubnetId => "$id-$_" } } 0 .. $#routes ]
      if $operation eq 'DescribeSubnets';

    my %target = ( igw => { GatewayId => 'igw-1' }, nat => { NatGatewayId => 'nat-1' } );

    return [
      map {
        { Associations => [ { SubnetId => "$id-$_" } ],
          Routes       => [ $target{ $routes[$_] } ? { DestinationCidrBlock => '0.0.0.0/0', %{ $target{ $routes[$_] } } } : () ],
        }
      } 0 .. $#routes
    ] if $operation eq 'DescribeRouteTables';

    die "unexpected $operation";
  }
}

########################################################################
sub choose_vpc {
########################################################################
  @warnings = ();

  my $ec2 = eval { Local::EC2->new( region => 'us-east-1', @_ ) };

  return $ec2 ? $ec2->get_vpc_id : $EVAL_ERROR;
}

my $main    = { name => 'sandbox', igw => 1, nat => 1, routes => [qw(igw igw nat nat)] };
my $default = { igw => 1, default => 1, routes => [qw(igw igw igw)] };

subtest 'one with an internet gateway' => sub {
  %vpcs = ( 'vpc-main' => $main, 'vpc-default' => { %{$default}, igw => 0, routes => [q{-}] } );

  is choose_vpc(), 'vpc-main', 'selected';
  like "@warnings", qr/using\sVPC\s\[vpc-main\]\s\(sandbox\).*NAT\sgateway:\s2,\spublic\ssubnets:\s2/xsm, 'says which and why';

  %vpcs = ( 'vpc-default' => $default );
  is choose_vpc(), 'vpc-default', 'public only';
  like "@warnings", qr/\(default\sVPC\).*one-shot\stasks\sonly/xsm, 'says what it is good for';

  # a NAT gateway is no use without a route to it
  %vpcs = ( 'vpc-main' => { %{$main}, routes => [qw(igw igw)] } );
  choose_vpc();
  like "@warnings", qr/one-shot\stasks\sonly/xsm, 'NAT gateway without a route';

  %vpcs = ( 'vpc-main' => { %{$main}, routes => [q{-}] } );
  choose_vpc();
  like "@warnings", qr/no\ssubnets\swith\sa\sroute/xsm, 'internet gateway without a route';
};

subtest 'more than one' => sub {
  %vpcs = ( 'vpc-a' => $default, 'vpc-b' => $main );

  is choose_vpc(), <<'END_OF_MESSAGE', 'message';
ERROR: found more than one VPC with an internet gateway:

  [vpc-b] (sandbox)
    private subnets with a NAT gateway: 2, public subnets: 2
  [vpc-a] (default VPC)
    public subnets: 3, no private subnets with a NAT gateway - one-shot tasks only, unless it has VPC endpoints

Add the one to use to the configuration file and run the command again.
For example:

  vpc_id: vpc-b
END_OF_MESSAGE

  is choose_vpc( vpc_id => 'vpc-a' ), 'vpc-a', 'vpc_id decides';
  is "@warnings", q{}, 'without a warning';
};

subtest 'none' => sub {
  %vpcs = ( 'vpc-main' => { %{$main}, igw => 0 } );
  like choose_vpc(), qr/could\snot\sfind\sa\sVPC.*add\sits\svpc_id/xsm, 'says what to do';
};

subtest 'only a description' => sub {
  %vpcs = ( 'vpc-main' => $main );

  local $fail{DescribeVpcs} = 1;
  is choose_vpc(), 'vpc-main', 'the name is optional';
  like "@warnings", qr/using\sVPC\s\[vpc-main\],/xsm, 'only the ID';
};

subtest 'profile' => sub {
  {
    package Local::Stack;

    sub get_no_profile { return $_[0]->{no_profile}; }
    sub log_warn { my ( undef, $format, @args ) = @_; push @warnings, sprintf $format, @args; return; }
  }

  my $check = sub {
    my ( $profile, $source, $environment, $no_profile ) = @_;

    @warnings = ();
    local $ENV{AWS_PROFILE} = $environment // q{};
    App::FargateStack::Init::_check_profile( bless( { no_profile => $no_profile }, 'Local::Stack' ), $profile, $source );

    return "@warnings";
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
