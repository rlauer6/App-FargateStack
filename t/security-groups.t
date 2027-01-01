#!/usr/bin/env perl

# Security groups that already exist, for a task

use strict;
use warnings;

use App::FargateStack::Builder::Events;
use App::FargateStack::Builder::SecurityGroup;
use App::FargateStack::Builder::Service;
use English qw(-no_match_vars);
use Test::More;

our @log;

# what is in AWS
my @groups = (
  { GroupId => 'sg-01', GroupName => 'my-app-sg',       VpcId => 'vpc-1' },
  { GroupId => 'sg-02', GroupName => 'postgres-access', VpcId => 'vpc-1' },
  { GroupId => 'sg-03', GroupName => 'redis-access',    VpcId => 'vpc-1' },
  { GroupId => 'sg-04', GroupName => 'postgres-access', VpcId => 'vpc-2' },
  { GroupId => 'sg-05', GroupName => 'mail',            VpcId => 'vpc-1' },
  { GroupId => 'sg-06', GroupName => 'ldap',            VpcId => 'vpc-1' },
  { GroupId => 'sg-07', GroupName => 'nfs',             VpcId => 'vpc-1' },
);

{

  package Local::EC2;

  sub new          { return bless {}, shift; }
  sub get_vpc_id   { return 'vpc-1'; }
  sub check_result { return; }

  sub describe_security_groups {
    my ( $self, $query, $filter ) = @_;

    my $attribute = $filter->{Name} eq 'group-id' ? 'GroupId' : 'GroupName';

    # as in AWS, * is a wildcard
    my $pattern = join q{.*}, map {quotemeta} split /[*]/xsm, $filter->{Values}->[0], -1;

    return [ grep { $_->{VpcId} eq 'vpc-1' && $_->{$attribute} =~ /\A$pattern\z/xsm } @groups ];
  }

  package Local::Stack;

  use Role::Tiny::With;

  with 'App::FargateStack::Builder::SecurityGroup';
  with 'App::FargateStack::Builder::Service';
  with 'App::FargateStack::Builder::Events';

  sub new {
    my ( $class, $security_groups, %task ) = @_;

    my $task = { type => 'task', arn => 'arn:task:1', %task };

    if ( defined $security_groups ) {
      $task->{security_groups} = $security_groups;
    }

    return bless {
      config => {
        cluster         => { name     => 'my-cluster', arn => 'arn:cluster' },
        events_role     => { arn      => 'arn:role' },
        security_groups => { fargate  => { group_id => 'sg-01' } },
        tasks           => { 'my-app' => $task },
      }
    }, $class;
  }

  sub common_args {
    my ( $self, @keys ) = @_;

    my %values = ( %{ $self->{config} }, config => $self->{config}, dryrun => q{} );

    return @values{@keys};
  }

  sub get_config             { return shift->{config}; }
  sub get_region             { return 'us-east-1'; }
  sub get_account            { return '123456789012'; }
  sub get_logger             { return shift; }
  sub get_subnets            { return { private => [qw(subnet-1 subnet-2)] }; }
  sub fetch_ec2              { return Local::EC2->new; }
  sub fetch_ecs              { return shift; }
  sub fetch_events           { return shift; }
  sub build_run_tags         { return []; }
  sub create_default         { return 'my-app-schedule'; }
  sub set_event_bus_name     { return; }
  sub target_exists          { return shift->{target}; }
  sub put_targets            { my ( $self, $name, $target ) = @_; $self->{target} = $target->[0]; return {}; }
  sub create_service         { my ( $self, %args ) = @_; $self->{service} = \%args; return {}; }
  sub list_services          { return shift->{deployed} ? ['arn:service/my-cluster/my-app'] : []; }
  sub describe_services      { return [ { networkConfiguration => { awsvpcConfiguration => shift->{deployed} } } ]; }
  sub cluster_exists         { return 1; }
  sub check_result           { return; }
  sub has_task_autoscaling   { return; }
  sub display_diffs          { return shift->{diffs}++; }
  sub inc_required_resources { return shift->{required}++; }
  sub inc_existing_resources { return shift->{existing}++; }
  sub info                   { return; }
  sub warn                   { return; } ## no critic
  sub log_debug              { return; }
  sub log_info               { my ( $self, $format, @args ) = @_; push @main::log, sprintf $format, @args; return; }
  sub log_warn               { my ( $self, $format, @args ) = @_; push @{ $self->{warnings} }, sprintf $format, @args; return; }
}

subtest 'groups of a task' => sub {
  my @tests = (
    [ 'not configured',       undef,                                 'sg-01' ],
    [ 'empty list',           [],                                    'sg-01' ],
    [ 'id',                   ['sg-02'],                             qw(sg-01 sg-02) ],
    [ 'name, in our VPC',     ['postgres-access'],                   qw(sg-01 sg-02) ],
    [ 'both, in order',       [qw(redis-access sg-02)],              qw(sg-01 sg-03 sg-02) ],
    [ 'the same group twice', [qw(postgres-access sg-02)],           qw(sg-01 sg-02) ],
    [ 'our own group',        [qw(my-app-sg sg-02)],                 qw(sg-01 sg-02) ],
    [ 'the maximum',          [qw(sg-02 sg-03 mail ldap my-app-sg)], qw(sg-01 sg-02 sg-03 sg-05 sg-06) ],
  );

  foreach my $test (@tests) {
    my ( $name, $configured, @expected ) = @{$test};

    my $before = $configured ? [ @{$configured} ] : undef;
    my $stack  = Local::Stack->new($configured);

    is_deeply [ $stack->task_security_groups('my-app') ],               \@expected, $name;
    is_deeply $stack->{config}->{tasks}->{'my-app'}->{security_groups}, $before,    'configuration is not changed';
  }

  my $stack = Local::Stack->new( ['mail'] );
  delete $stack->{config}->{security_groups};
  is_deeply [ $stack->task_security_groups('my-app') ], [ undef, 'sg-05' ], 'plan before our group is created';
};

subtest 'not valid' => sub {
  my @tests = (
    [ 'unknown name', ['mysql-access'],
      qr/security\sgroup\s\[mysql-access\]\sof\stask\s\[my-app\]\sis\snot\sin\sVPC\s\[vpc-1\]/xsm
    ],
    [ 'unknown id',        ['sg-99'],                       qr/\[sg-99\]\sof\stask/xsm ],
    [ 'id in another VPC', ['sg-04'],                       qr/\[sg-04\]\sof\stask\s\[my-app\]\sis\snot\sin\sVPC/xsm ],
    [ 'wildcard',          ['postgres*'],                   qr/\[postgres[*]\]\sof\stask/xsm ],
    [ 'too many',          [qw(sg-02 sg-03 mail ldap nfs)], qr/has\s5\ssecurity\sgroups\sand\sthe\smaximum\sis\s4/xsm ],
    [ 'not a list',        'sg-02',                         qr/must\sbe\sa\slist/xsm ],
    [ 'not names',         [ { group_id => 'sg-02' } ],     qr/must\sbe\sa\slist\sof\snames\sor\sids/xsm ],
    [ 'empty name',        [q{}],                           qr/must\sbe\sa\slist/xsm ],
  );

  foreach my $test (@tests) {
    my ( $name, $configured, $error ) = @{$test};

    my $stack = Local::Stack->new($configured);

    ok !eval { $stack->check_security_groups; return 1; }, $name;
    like $EVAL_ERROR, $error, 'says why';
  }
};

subtest 'check' => sub {
  @log = ();
  ok +Local::Stack->new( [qw(postgres-access redis-access)] )->check_security_groups, 'valid';
  is_deeply \@log, ['security-group: [my-app] also uses: [sg-02,sg-03]'], 'shown in plan';

  @log = ();
  ok +Local::Stack->new->check_security_groups, 'not configured';
  is_deeply \@log, [], 'nothing to show';
};

subtest 'service' => sub {
  my $stack = Local::Stack->new( ['postgres-access'], type => 'daemon' );
  $stack->build_service( 'my-app', 1 );
  is_deeply $stack->{service}->{security_groups}, [qw(sg-01 sg-02)], 'created with both groups';
};

subtest 'scheduled task' => sub {
  my $stack = Local::Stack->new;
  my $groups
    = sub { return $stack->{target}->{EcsParameters}->{NetworkConfiguration}->{awsvpcConfiguration}->{SecurityGroups}; };

  $stack->create_event_target('my-app');
  is_deeply $groups->(), ['sg-01'], 'only our group';

  $stack->{config}->{tasks}->{'my-app'}->{security_groups} = ['postgres-access'];
  $stack->create_event_target('my-app');
  is $stack->{diffs}, 1, 'the target is different';
  is_deeply $groups->(), [qw(sg-01 sg-02)], 'group added';

  $stack->create_event_target('my-app');
  is $stack->{diffs},    1, 'no change the next time';
  is $stack->{existing}, 1, 'target exists';

  delete $stack->{config}->{tasks}->{'my-app'}->{security_groups};
  $stack->create_event_target('my-app');
  is_deeply $groups->(), ['sg-01'], 'group removed';
};

subtest 'service that exists' => sub {
  my @tests = (
    # in the task, of the service, expected
    [ 'not configured',  undef,               [qw(sg-01 sg-99)],       undef ],
    [ 'the same',        ['postgres-access'], [qw(sg-02 sg-01)],       undef ],
    [ 'added',           ['postgres-access'], ['sg-01'],               [qw(sg-01 sg-02)] ],
    [ 'another one',     ['redis-access'],    [qw(sg-01 sg-02)],       [qw(sg-01 sg-03)] ],
    [ 'added by others', ['postgres-access'], [qw(sg-01 sg-02 sg-99)], [qw(sg-01 sg-02)] ],
    [ 'empty list',      [],                  [qw(sg-01 sg-02)],       ['sg-01'] ],
  );

  foreach my $test (@tests) {
    my ( $name, $configured, $current, $expected ) = @{$test};

    my $stack = Local::Stack->new( $configured, type => 'daemon' );
    $stack->{deployed} = { subnets => ['subnet-9'], assignPublicIp => 'DISABLED', securityGroups => $current };
    $stack->{warnings} = [];

    my $change = $stack->service_security_group_change('my-app');
    $stack->check_service_security_groups;

    if ($expected) {
      is_deeply $change->{network_configuration},
        { awsvpcConfiguration => { subnets => ['subnet-9'], assignPublicIp => 'DISABLED', securityGroups => $expected } },
        $name;
      like "@{$stack->{warnings}}", qr/Run\supdate-service\smy-app/xsm, 'plan says what to do';
    }
    else {
      is $change, undef, $name;
      is_deeply $stack->{warnings}, [], 'nothing to do';
    }
  }

  my $stack = Local::Stack->new( ['mail'], type => 'daemon' );
  $stack->{warnings} = [];
  $stack->check_service_security_groups;
  is_deeply $stack->{warnings}, [], 'service that is not deployed';

  $stack             = Local::Stack->new( ['mail'] );
  $stack->{deployed} = { securityGroups => ['sg-01'] };
  $stack->{warnings} = [];
  $stack->check_service_security_groups;
  is_deeply $stack->{warnings}, [], 'not a service';
};

done_testing;
