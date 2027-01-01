#!/usr/bin/env perl

# Who can use the load balancer. Nobody may be locked out if a step fails,
# and it may never be open when it should not be.

use strict;
use warnings;

use App::FargateStack::Builder;
use App::FargateStack::Builder::HTTPService;
use App::FargateStack::Builder::SecurityGroup;
use English qw(-no_match_vars);
use Test::More;

our ( %aws, @log, @steps, %fail );

my %names = ( 'sg-task' => 'demo-sg', 'sg-alb' => 'demo-alb-sg', 'sg-zscaler' => 'zscaler', 'sg-office' => 'office' );

{

  package Local::AWS;

  sub new          { return bless {}, shift; }
  sub get_vpc_id   { return 'vpc-1'; }
  sub get_error    { return $main::aws{error} // q{}; }
  sub check_result { my ($self) = @_; die "simulated error\n" if delete $main::aws{error}; return 1; }

  sub describe_security_groups {
    my ( $self, $query, $filter ) = @_;

    my $value = $filter->{Values}->[0];

    return [ map { { GroupId => $_, GroupName => $names{$_} } }
        grep { $value eq ( $filter->{Name} eq 'group-id' ? $_ : $names{$_} ) } keys %names ];
  }

  sub describe_security_group {
    my ( $self, $name ) = @_;

    return if $main::aws{no_group};

    return { GroupId => 'sg-alb', GroupName => $name };
  }

  sub describe_security_group_rules {
    my ( $self, %args ) = @_;

    return [
      map {
        { %{$_} }
      } @{ $main::aws{rules}->{ $args{group_id} } // [] }
    ];
  }

  sub create_security_group { push @main::steps, 'create group'; delete $main::aws{no_group}; return 'sg-alb'; }

  sub authorize_security_group_ingress {
    my ( $self, %args ) = @_;

    push @main::steps,                                "open $args{port}";
    push @{ $main::aws{rules}->{ $args{group_id} } }, main::rule( $args{port}, $args{cidr} );

    return 1;
  }

  sub revoke_security_group_rules {
    my ( $self, $group_id, @ids ) = @_;

    if ( $main::fail{revoke} ) {
      $main::aws{error} = 'denied';
      return;
    }

    my %ids = map { $_ => 1 } @ids;
    push @main::steps, 'close ' . join q{,},
      map { $_->{FromPort} } grep { $ids{ $_->{SecurityGroupRuleId} } } @{ $main::aws{rules}->{$group_id} };
    $main::aws{rules}->{$group_id} = [ grep { !$ids{ $_->{SecurityGroupRuleId} } } @{ $main::aws{rules}->{$group_id} } ];

    return 1;
  }

  # load balancer
  sub describe_load_balancer { return { SecurityGroups => [ @{ $main::aws{attached} } ], VpcId => 'vpc-1' }; }
  sub describe_listeners     { return [ { Port => 443 }, { Port => 80 } ]; }

  sub set_security_groups {
    my ( $self, $arn, @groups ) = @_;

    if ( $main::fail{attach} ) {
      $main::aws{error} = 'denied';
      return;
    }

    push @main::steps, 'attach ' . join q{,}, @groups;
    $main::aws{attached} = [@groups]
      if !$main::fail{attach_later};

    return 1;
  }

  sub create_load_balancer {
    my ( $self, %args ) = @_;

    push @main::steps, 'create ' . join q{,}, @{ $args{security_groups} };
    $main::aws{attached} = $args{security_groups};

    return { LoadBalancers => [ { LoadBalancerArn => 'arn:alb' } ] };
  }

  package Local::Stack;

  use Role::Tiny::With;

  with 'App::FargateStack::Builder::SecurityGroup';
  with 'App::FargateStack::Builder::HTTPService';

  sub new {
    my ( $class, $groups, %alb ) = @_;

    my $alb = { arn => 'arn:alb', port => 443, redirect_80 => 1, type => 'public', %alb };

    if ($groups) {
      $alb->{security_groups} = $groups;
    }

    return bless {
      dryrun => q{},
      ours   => 1,
      config => {
        app             => { name => 'demo' },
        alb             => $alb,
        security_groups => { fargate => { group_id => 'sg-task' }, alb => { group_id => 'sg-alb' } },
        tasks           => { web     => { type     => 'https', target_group_arn => 'arn:tg' } },
      },
    }, $class;
  }

  sub common_args {
    my ( $self, @keys ) = @_;

    my %values = ( %{ $self->{config} }, config => $self->{config}, dryrun => $self->{dryrun} );

    return @values{@keys};
  }

  sub get_config             { return shift->{config}; }
  sub get_http               { return 'web'; }
  sub is_https               { return 1; }
  sub is_our_alb             { return shift->{ours}; }
  sub alb_is_shared          { return shift->{shared}; }
  sub create_default         { return 'demo-alb-sg'; }
  sub fetch_ec2              { return Local::AWS->new; }
  sub fetch_elbv2            { return Local::AWS->new; }
  sub get_create_alb         { return shift->{create}; }
  sub select_alb_subnets     { return [qw(subnet-1 subnet-2)]; }
  sub set_alb                { return; }
  sub log_debug              { return; }
  sub log_info               { return; }
  sub log_error              { return; }
  sub log_trace              { return; }
  sub log_warn               { my ( $self, $format, @args ) = @_; push @main::log, sprintf $format, @args; return; }
  sub inc_required_resources { return; }
  sub inc_existing_resources { return; }
}

my $rule_id = 0;

########################################################################
sub rule {
########################################################################
  my ( $port, $cidr, %args ) = @_;

  return {
    SecurityGroupRuleId => 'sgr-' . ++$rule_id,
    IsEgress            => 0,
    IpProtocol          => 'tcp',
    FromPort            => $port,
    ToPort              => $port,
    CidrIpv4            => $cidr,
    %args,
  };
}

########################################################################
# a load balancer that is open for everyone
########################################################################
sub reset_aws {
########################################################################
  my (%args) = @_;

  %aws = (
    attached => ['sg-alb'],
    rules    => {
      'sg-alb' =>
        [ rule( 443, '0.0.0.0/0' ), rule( 80, '0.0.0.0/0' ), rule( 443, '198.51.100.0/24' ), rule( 22, '0.0.0.0/0' ) ],
      'sg-zscaler' => [ rule( 443, '203.0.113.0/24' ), rule( 80, '203.0.113.0/24' ) ],
      'sg-office'  => [ rule( 400, '192.0.2.0/24', ToPort => 500 ) ],
    },
    %args,
  );

  @log   = ();
  @steps = ();
  %fail  = ();

  return;
}

########################################################################
sub is_open {
########################################################################
  return
    scalar grep { $_->{CidrIpv4} eq '0.0.0.0/0' && $_->{FromPort} != 22 }
    map { @{ $aws{rules}->{$_} // [] } } @{ $aws{attached} };
}

subtest 'load balancer that exists' => sub {
  reset_aws();

  my $stack = Local::Stack->new( ['zscaler'] );
  $stack->{dryrun} = '(dryrun)';
  ok $stack->check_alb_access, 'valid';
  $stack->restrict_alb;
  is_deeply \@steps, [], 'plan changes nothing';
  is_deeply \@log,
    [
    'http-service: the security groups [sg-alb] of the load balancer will be changed to [sg-alb,sg-zscaler]...(dryrun)',
    'http-service: port [443] of the load balancer will be closed for [0.0.0.0/0]...(dryrun)',
    'http-service: port [80] of the load balancer will be closed for [0.0.0.0/0]...(dryrun)',
    ],
    'and shows it';
  ok !$stack->{config}->{security_groups}->{alb}->{restricted}, 'not recorded';

  $stack->{dryrun} = q{};
  $stack->restrict_alb;
  is_deeply \@steps, [ 'attach sg-alb,sg-zscaler', 'close 443,80' ], 'attached first, then closed';
  ok !is_open(), 'not open';
  is_deeply [ map {"$_->{FromPort} $_->{CidrIpv4}"} @{ $aws{rules}->{'sg-alb'} } ], [ '443 198.51.100.0/24', '22 0.0.0.0/0' ],
    'other rules are not changed';

  @steps = @log = ();
  $stack->restrict_alb;
  is_deeply [ \@steps, \@log ], [ [], [] ], 'no change the next time';

  $stack->{config}->{alb}->{security_groups} = [ 'sg-zscaler', 'sg-alb' ];
  $stack->restrict_alb;
  is_deeply \@steps, [], 'our own group in the list';

  $stack->{config}->{alb}->{security_groups} = [qw(sg-office zscaler)];
  $stack->restrict_alb;
  is_deeply \@steps, ['attach sg-alb,sg-office,sg-zscaler'], 'another list';

  @steps = @log = ();
  delete $stack->{config}->{alb}->{security_groups};
  ok $stack->{config}->{security_groups}->{alb}->{restricted}, 'recorded';
  $stack->restrict_alb;
  is_deeply \@steps, [], 'removed from the configuration, nothing changes';
  like "@log", qr/still\srestricted/xsm, 'plan says so';
};

subtest 'errors leave it open' => sub {
  foreach my $step (qw(attach attach_later revoke)) {
    reset_aws();
    $fail{$step} = 1;

    my $stack = Local::Stack->new( ['zscaler'] );
    ok !eval { $stack->restrict_alb; return 1; },                 "$step fails";
    ok is_open(),                                                 'still open';
    ok !$stack->{config}->{security_groups}->{alb}->{restricted}, 'not recorded';

    %fail = ();
    $stack->restrict_alb;
    ok !is_open(), 'finished by the next apply';
  }

  reset_aws();
  $fail{attach_later} = 1;
  ok !eval { Local::Stack->new( ['zscaler'] )->restrict_alb; return 1; }, 'not attached yet';
  like $EVAL_ERROR, qr/does\snot\shave\sthe\ssecurity\sgroups\s\[sg-zscaler\]\syet,\sand\sis\sstill\sopen/xsm, 'says so';
};

subtest 'new load balancer' => sub {
  reset_aws( no_group => 1, attached => [] );
  $aws{rules}->{'sg-alb'} = [];

  my $stack = Local::Stack->new( ['zscaler'], arn => undef, create => 1 );
  delete $stack->{config}->{security_groups}->{alb};

  $stack->{dryrun} = '(dryrun)';
  ok $stack->check_alb_access, 'valid';
  $stack->create_alb;
  $stack->restrict_alb;
  is_deeply \@steps, [], 'plan';
  like "@log", qr/only\s\[sg-zscaler\]\swill\sdecide/xsm, 'shows who can use it';

  $stack->{dryrun} = q{};
  $stack->create_alb;
  $stack->restrict_alb;
  is_deeply \@steps, [ 'create group', 'create sg-alb,sg-zscaler' ], 'never open';
  ok $stack->{config}->{security_groups}->{alb}->{restricted}, 'recorded';

  # the group of an earlier apply that did not finish
  reset_aws( attached => [] );
  $stack = Local::Stack->new( ['zscaler'], arn => undef, create => 1 );
  $stack->create_alb;
  is_deeply \@steps, [ 'close 443,80', 'create sg-alb,sg-zscaler' ], 'closed before it is created';

  reset_aws( attached => [], no_group => 1 );
  $stack = Local::Stack->new( undef, arn => undef, create => 1 );
  $stack->create_alb;
  is_deeply \@steps, [ 'create group', 'open 443', 'open 80', 'create sg-alb' ], 'open without security_groups';
};

subtest 'warnings' => sub {
  reset_aws();
  my $stack = Local::Stack->new( ['office'] );
  $stack->{dryrun} = '(dryrun)';
  $stack->restrict_alb;
  like "@log",   qr/none\sof\sthe\ssecurity\sgroups\s\[sg-office\]\sopens\sport\s\[80\]/xsm, 'port that is not open';
  unlike "@log", qr/opens\sport\s\[443\]/xsm,                                                'range of ports';

  reset_aws();
  $stack           = Local::Stack->new( ['zscaler'] );
  $stack->{dryrun} = '(dryrun)';
  $stack->{shared} = 1;
  $stack->restrict_alb;
  like "@log", qr/other\sservices\suse\sthis/xsm, 'shared';
};

subtest 'not valid' => sub {
  foreach my $test (
    [ 'empty list',    [],          qr/security_groups\sof\sthe\sload\sbalancer\sis\sempty/xsm ],
    [ 'only ours',     ['sg-alb'],  qr/is\sempty/xsm ],
    [ 'not a list',    'zscaler',   qr/of\sthe\sload\sbalancer\smust\sbe\sa\slist/xsm ],
    [ 'unknown group', ['unknown'], qr/\[unknown\]\sof\sthe\sload\sbalancer\sis\snot\sin\sVPC/xsm ],
  ) {
    my ( $name, $groups, $error ) = @{$test};

    reset_aws();
    ok !eval { Local::Stack->new($groups)->check_alb_access; return 1; }, $name;
    like $EVAL_ERROR, $error, 'says why';
  }

  reset_aws();
  my $stack = Local::Stack->new( ['zscaler'] );
  $stack->{ours} = 0;
  ok !eval { $stack->check_alb_access; return 1; }, 'load balancer of someone else';
  like $EVAL_ERROR, qr/did\snot\screate\sthe\sload\sbalancer/xsm, 'says why';

  reset_aws( attached => ['sg-other'] );
  ok !eval { Local::Stack->new( ['zscaler'] )->check_alb_access; return 1; }, 'our group is not attached';
  like $EVAL_ERROR, qr/does\snot\shave\sthe\ssecurity\sgroup\s\[demo-alb-sg\]/xsm, 'says why';

  reset_aws();
  $stack = Local::Stack->new( ['zscaler'] );
  $stack->{config}->{security_groups}->{alb}->{group_id} = 'sg-office';
  ok !eval { $stack->check_alb_access; return 1; }, 'another group is recorded';
};

subtest 'allow_ports' => sub {
  # a load balancer that was found has the group of the tasks
  reset_aws( attached => [qw(sg-other sg-task)] );

  my $stack = Local::Stack->new;
  ok $stack->check_alb_access, 'not configured';

  $stack->{config}->{tasks}->{web}->{allow_ports} = [8080];
  ok $stack->check_alb_access, 'port that the load balancer does not have';

  $stack->{config}->{tasks}->{web}->{allow_ports} = [ 8080, 'http' ];
  ok !eval { $stack->check_alb_access; return 1; }, 'port of the load balancer';
  like $EVAL_ERROR, qr/would\salso\sopen\sport\s\[80\]\sof\sthe\sload\sbalancer/xsm, 'says why';

  reset_aws();
  ok $stack->check_alb_access, 'our load balancer does not have that group';
};

done_testing;
