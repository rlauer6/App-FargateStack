#!/usr/bin/env perl

# allow_ports opens ports in our security group for the VPC

use strict;
use warnings;

use App::EC2;
use App::FargateStack::Builder::SecurityGroup;
use English qw(-no_match_vars);
use Test::More;

our ( @rules, @log, %resources );
our @vpc_ranges = qw(10.0.0.0/16);
our $calls      = 0;

{

  package Local::EC2;

  sub new             { return bless {}, shift; }
  sub check_result    { return; }
  sub vpc_cidr_blocks { return @main::vpc_ranges; }

  sub describe_security_group_rules {
    $main::calls++;
    return [
      map {
        { %{$_} }
      } @main::rules
    ];
  }

  sub authorize_security_group_ingress {
    my ( $self, %args ) = @_;

    main::add_rule( @args{qw(port cidr description)} );

    return 1;
  }

  sub revoke_security_group_rules {
    my ( $self, $group_id, @ids ) = @_;

    my %ids = map { $_ => 1 } @ids;
    @main::rules = grep { !$ids{ $_->{SecurityGroupRuleId} } } @main::rules;

    return 1;
  }

  package Local::Stack;

  use Role::Tiny::With;

  with 'App::FargateStack::Builder::SecurityGroup';

  sub new {
    my ( $class, %tasks ) = @_;

    return bless {
      dryrun => q{},
      config => { app => { name => 'demo' }, security_groups => { fargate => { group_id => 'sg-1' } }, tasks => \%tasks },
    }, $class;
  }

  sub common_args {
    my ( $self, @keys ) = @_;

    my %values = ( %{ $self->{config} }, config => $self->{config}, dryrun => $self->{dryrun} );

    return @values{@keys};
  }

  sub fetch_ec2              { return Local::EC2->new; }
  sub log_info               { return; }
  sub log_warn               { my ( $self, $format, @args ) = @_; push @main::log, sprintf $format, @args; return; }
  sub inc_required_resources { $main::resources{required}++; return; }
  sub inc_existing_resources { $main::resources{existing}++; return; }
}

my $id = 0;

########################################################################
sub add_rule {
########################################################################
  my ( $port, $cidr, $description, %args ) = @_;

  push @rules,
    {
    SecurityGroupRuleId => 'sgr-' . ++$id,
    IsEgress            => 0,
    IpProtocol          => 'tcp',
    FromPort            => $port,
    ToPort              => $port,
    CidrIpv4            => $cidr,
    Description         => $description,
    %args,
    };

  return;
}

########################################################################
sub run_build {
########################################################################
  my ($stack) = @_;

  @log       = ();
  %resources = ();
  $calls     = 0;

  $stack->build_allow_ports;

  return join q{ }, sort map {"$_->{FromPort}:$_->{CidrIpv4}"} grep { $_->{CidrIpv4} } @rules;
}

subtest 'ports' => sub {
  my $stack = Local::Stack->new(
    web    => { allow_ports => [ 'http',  8080 ] },
    api    => { allow_ports => [ 'HTTPS', 80, '8080' ] },
    worker => {},
  );
  is_deeply [ $stack->allowed_ports ], [qw(80 443 8080)], 'of all tasks';
  ok $stack->allowed_ports, 'true if there are any';

  foreach my $test (
    [ 'name',       ['postgres'], qr/\[postgres\]\sin\sallow_ports\sof\stask\s\[web\]\sis\snot\sa\sport/xsm ],
    [ 'zero',       [0],          qr/\[0\]/xsm ],
    [ 'too large',  [65_536],     qr/\[65536\]/xsm ],
    [ 'range',      ['80-90'],    qr/\[80-90\]/xsm ],
    [ 'empty',      [q{}],        qr/\[\]\sin\sallow_ports/xsm ],
    [ 'hash',       [ {} ],       qr/not\sa\sport/xsm ],
    [ 'not a list', 80,           qr/must\sbe\sa\slist/xsm ],
  ) {
    my ( $name, $ports, $error ) = @{$test};

    ok !eval { Local::Stack->new( web => { allow_ports => $ports } )->check_security_groups; return 1; }, $name;
    like $EVAL_ERROR, $error, 'says why';
  }
};

subtest 'open and close' => sub {
  # the rule for the load balancer, and one that somebody added
  add_rule( 80, undef, undef, ReferencedGroupInfo => { GroupId => 'sg-alb' } );
  add_rule( 22, '10.1.0.0/16', 'office' );

  my $stack = Local::Stack->new( web => { allow_ports => [ 'http', 8080 ] } );
  my $group = $stack->{config}->{security_groups}->{fargate};

  $stack->{dryrun} = '(dryrun)';
  is run_build($stack), '22:10.1.0.0/16', 'plan changes nothing';
  is_deeply \@log,
    [
    'security-group: port [80] will be opened for [10.0.0.0/16]...(dryrun)',
    'security-group: port [8080] will be opened for [10.0.0.0/16]...(dryrun)',
    ],
    'plan shows the ports';
  is $resources{required}, 2, 'two resources';
  ok !$group->{allowed_ports}, 'not recorded';

  $stack->{dryrun} = q{};
  is run_build($stack), '22:10.1.0.0/16 8080:10.0.0.0/16 80:10.0.0.0/16', 'apply opens them';
  is_deeply $group->{allowed_ports}, [qw(80 8080)], 'recorded';
  is $rules[-1]->{Description}, 'allow_ports of demo', 'description';

  run_build($stack);
  is_deeply \@log, [], 'no change the next time';
  is_deeply \%resources, { existing => 2 }, 'they exist';

  $stack->{config}->{tasks}->{web}->{allow_ports} = [8080];
  is run_build($stack), '22:10.1.0.0/16 8080:10.0.0.0/16', 'one is closed';
  like "@log", qr/\[80\]\swill\sbe\sclosed/xsm, 'and shown';

  {
    local @vpc_ranges = qw(10.0.0.0/16 10.2.0.0/16);
    is run_build($stack), '22:10.1.0.0/16 8080:10.0.0.0/16 8080:10.2.0.0/16', 'new range of the VPC';
  }
  is run_build($stack), '22:10.1.0.0/16 8080:10.0.0.0/16', 'range removed from the VPC';

  delete $stack->{config}->{tasks}->{web}->{allow_ports};
  $stack->{dryrun} = '(dryrun)';
  is run_build($stack), '22:10.1.0.0/16 8080:10.0.0.0/16', 'plan closes nothing';
  ok $group->{allowed_ports}, 'still recorded';

  $stack->{dryrun} = q{};
  is run_build($stack), '22:10.1.0.0/16', 'the last one is closed';
  ok !exists $group->{allowed_ports}, 'record removed';
  is scalar @rules, 2, 'other rules are not changed';

  run_build($stack);
  is $calls, 0, 'no AWS calls without allow_ports';
};

subtest 'rules of others' => sub {
  @rules = ();
  add_rule( 80,   '10.0.0.0/16', 'added by hand' );
  add_rule( 8080, '10.0.0.0/16', 'allow_ports of another-app' );

  my $stack = Local::Stack->new( web => { allow_ports => ['http'] } );
  is run_build($stack), '8080:10.0.0.0/16 80:10.0.0.0/16', 'already open';
  is_deeply \@log, [], 'nothing to do';

  $stack->{config}->{tasks}->{web}->{allow_ports} = [];
  is run_build($stack), '8080:10.0.0.0/16 80:10.0.0.0/16', 'not ours, so not closed';
};

subtest 'first plan' => sub {
  my $stack = Local::Stack->new( web => { allow_ports => ['http'] } );
  delete $stack->{config}->{security_groups}->{fargate}->{group_id};
  $stack->{dryrun} = '(dryrun)';

  run_build($stack);
  is $calls,      0, 'there is no group to look at';
  is scalar @log, 1, 'shows the port';
};

subtest 'ranges of the VPC' => sub {
  no warnings qw(once redefine);

  my $vpc = {
    VpcId                   => 'vpc-1',
    CidrBlock               => '10.0.0.0/16',
    CidrBlockAssociationSet => [
      { CidrBlock => '10.0.0.0/16', CidrBlockState => { State => 'associated' } },
      { CidrBlock => '10.1.0.0/16', CidrBlockState => { State => 'disassociated' } },
      { CidrBlock => '10.2.0.0/16', CidrBlockState => { State => 'associated' } },
    ]
  };

  local *App::EC2::get_vpc_id    = sub { return 'vpc-1'; };
  local *App::EC2::check_result  = sub { return; };
  local *App::EC2::describe_vpcs = sub { return [ { VpcId => 'vpc-2' }, $vpc ]; };

  is_deeply [ App::EC2->can('vpc_cidr_blocks')->('App::EC2') ], [qw(10.0.0.0/16 10.2.0.0/16)], 'associated ranges';
};

done_testing;
