#!/usr/bin/env perl

# Scheduled tasks use EventBridge Scheduler, and rules are only deleted

use strict;
use warnings;

use App::FargateStack;
use App::FargateStack::Builder;
use App::Scheduler;
use English qw(-no_match_vars);
use JSON;
use Test::More;

our ( %aws, @calls, @log );

my $ACCOUNT = '123456789012';
my $CLUSTER = "arn:aws:ecs:us-east-1:$ACCOUNT:cluster/my-app-cluster";
my $GROUP   = "arn:aws:scheduler:us-east-1:$ACCOUNT:schedule-group/my-app";
my $ROLE    = 'SchedulerMyAppRole';

{

  package Local::AWS;

  sub fail { my ( $self, $error ) = @_; $main::aws{error} = $error; return; }

  sub check_result {
    my ( $self, @args ) = @_;

    pop @args
      if @args % 2;
    my %args  = @args;
    my $error = delete $main::aws{error};

    return 1
      if !$error;
    return 0
      if $args{regexp} && $error =~ $args{regexp};
    die "$args{message}\n$error\n";
  }

  # EventBridge Scheduler
  sub not_found { return App::Scheduler->not_found; }

  sub get_schedule_group {
    my ($self) = @_;

    my $group = $main::aws{group};

    if ( $group && $group->{State} eq 'DELETING' && $group->{checks}-- <= 0 ) {
      $group = delete $main::aws{group} ? undef : undef;
    }

    return $group // $self->fail('API ERROR(404)');
  }

  sub get_schedule_group_tags { return $main::aws{group}->{tags}; }

  sub create_schedule_group {
    my ( $self, $name, $tags ) = @_;
    die "ConflictException\n"
      if $main::aws{group};
    push @main::calls, "create group $name";
    $main::aws{group} = { Arn => $GROUP, State => 'ACTIVE', tags => $tags };
    return $GROUP;
  }

  sub get_schedule { my ( $self, $group, $name ) = @_; return $main::aws{schedules}->{$name} // $self->fail('API ERROR(404)'); }

  # AWS adds its own defaults, and leaves out what is false
  sub create_schedule {
    my ( $self, %args ) = @_;

    push @main::calls, "create schedule $args{name}";

    my $target = JSON::decode_json( JSON::encode_json( $args{target} ) );
    delete $target->{EcsParameters}->{EnableExecuteCommand};
    $target->{RetryPolicy} = { MaximumRetryAttempts => 185 };

    return $main::aws{schedules}->{ $args{name} } = {
      State                      => $args{state} ? 'ENABLED' : 'DISABLED',
      ScheduleExpression         => $args{schedule},
      ScheduleExpressionTimezone => $args{timezone},
      Target                     => $target,
    };
  }

  sub update_schedule {
    my ( $self, %args ) = @_;

    push @main::calls, "update schedule $args{name}";
    push @main::calls, 'with state'
      if exists $args{state};

    my $schedule = $main::aws{schedules}->{ $args{name} };
    @{$schedule}{qw(ScheduleExpression Target)} = @args{qw(schedule target)};
    return $schedule;
  }

  sub enable_schedule  { my ( $self, $group, $name ) = @_; return $self->_state( $name, 'ENABLED' ); }
  sub disable_schedule { my ( $self, $group, $name ) = @_; return $self->_state( $name, 'DISABLED' ); }

  sub _state {
    my ( $self, $name, $state ) = @_;
    push @main::calls, "$name $state";
    return $main::aws{schedules}->{$name}->{State} = $state;
  }

  sub list_schedules {
    return [ map { { Name => $_ } } sort keys %{ $main::aws{schedules} // {} } ];
  }

  sub delete_schedule {
    my ( $self, $group, $name ) = @_;
    push @main::calls, "delete schedule $name";
    return delete $main::aws{schedules}->{$name} ? {} : $self->fail('API ERROR(404)');
  }

  sub delete_schedule_group {
    my ( $self, $name ) = @_;
    push @main::calls, "delete group $name";
    delete @main::aws{qw(group schedules)};
    return {};
  }

  # IAM
  sub role_exists {
    my ( $self, $name ) = @_;
    return $main::aws{roles}->{$name} ? { Role => { Arn => "arn:role/$name" } } : $self->fail('NoSuchEntity');
  }

  sub create_role {
    my ( $self, $name, $trust ) = @_;
    push @main::calls, "create role $name";
    $main::aws{roles}->{$name} = { trust => $trust };
    return "arn:role/$name";
  }

  sub get_error { return; }

  sub get_role_policy {
    my ( $self, $name, $policy ) = @_;
    return ( $main::aws{roles}->{$name} // {} )->{$policy} // $self->fail('NoSuchEntity');
  }

  sub put_role_policy {
    my ( $self, %args ) = @_;
    push @main::calls, "put policy $args{policy_name}";
    return $main::aws{roles}->{ $args{role_name} }->{ $args{policy_name} } = $args{policy};
  }

  sub delete_role_policy { my ( $self, $name, $policy ) = @_; return delete $main::aws{roles}->{$name}->{$policy}; }

  sub delete_role {
    my ( $self, $name ) = @_;
    push @main::calls, "delete role $name";
    return delete $main::aws{roles}->{$name};
  }

  # EventBridge
  sub set_event_bus_name { my ( $self, $name ) = @_; return $main::aws{bus} = $name; }

  sub describe_rule {
    my ( $self, $name ) = @_;
    return $main::aws{rules}->{"$main::aws{bus}/$name"} // $self->fail('ResourceNotFoundException');
  }

  sub target_exists { my ( $self, $name ) = @_; return $main::aws{rules}->{"$main::aws{bus}/$name"}; }

  sub list_rules_by_target {
    return [ map {m{\Adefault/(.*)}xsm} sort keys %{ $main::aws{rules} // {} } ];
  }

  sub disable_rule {
    my ( $self, $name ) = @_;
    push @main::calls, "disable rule $name";
    $main::aws{rules}->{"$main::aws{bus}/$name"}->{State} = 'DISABLED';
    return {};
  }

  sub remove_targets { return {}; }

  sub delete_rule {
    my ( $self, $name ) = @_;
    push @main::calls, "delete rule $name";
    return delete $main::aws{rules}->{"$main::aws{bus}/$name"};
  }

  sub list_targets_by_rule { my ( $self, $name ) = @_; return [ $main::aws{rules}->{"default/$name"} ]; }

  package Local::Stack;

  use parent -norequire, qw(App::FargateStack);

  sub new                    { my ( $class, %options ) = @_; return bless {%options}, $class; }
  sub get                    { my ( $self, $name ) = @_; return $self->{$name}; }
  sub set                    { my ( $self, $name, $value ) = @_; return $self->{$name} = $value; }
  sub get_config             { return shift->{config}; }
  sub get_dryrun             { return shift->{dryrun}; }
  sub get_cache              { return q{}; }
  sub get_args               { return @{ shift->{args} // [] }; }
  sub get_force              { return 1; }
  sub get_region             { return 'us-east-1'; }
  sub get_account            { return $ACCOUNT; }
  sub get_subnets            { return shift->{subnets} // { private => [qw(subnet-1 subnet-2)] }; }
  sub get_required_resources { return shift->{required_resources}; }
  sub set__var_pool          { return; }
  sub taskdef_has_changed    { my ( $self, $name ) = @_; return ( $self->{changed} // q{} ) eq $name; }
  sub display_diffs          { return; }
  sub _group_wait            { return push @main::calls, 'wait'; }
  sub fetch_scheduler        { return bless {}, 'Local::AWS'; }
  sub fetch_iam              { return bless {}, 'Local::AWS'; }
  sub fetch_events           { return bless {}, 'Local::AWS'; }
  sub log_debug              { return; }
  sub log_trace              { return; }
  sub log_info               { return; }
  sub log_warn               { my ( $self, $format, @args ) = @_; push @main::log, sprintf $format, @args; return; }
  sub log_error              { my ( $self, @args ) = @_; push @main::log, @args; return; }
}

########################################################################
sub config {
########################################################################
  return {
    app             => { name    => 'my-app' },
    cluster         => { name    => 'my-app-cluster', arn => $CLUSTER },
    role            => { arn     => 'arn:role/execution' },
    task_role       => { arn     => 'arn:role/task' },
    security_groups => { fargate => { group_id => 'sg-1' } },
    tasks           => {
      report => { type => 'task',   schedule => 'weekdays at 07:00', arn => 'report:1' },
      sync   => { type => 'task',   schedule => 'every 6 hours',     arn => 'sync:1' },
      web    => { type => 'daemon', schedule => 'daily at 02:00' },  # has no effect
    },
  };
}

########################################################################
# plan or apply. Returns the number of changes.
########################################################################
sub build {
########################################################################
  my ( $config, $dryrun, %options ) = @_;

  @log   = ();
  @calls = ();

  my $stack = Local::Stack->new( config => $config, dryrun => $dryrun ? '(dryrun)' : q{}, %options );
  $stack->check_schedules;
  $stack->build_schedules;

  die "plan must not change anything: @calls\n"
    if $dryrun && @calls;

  return App::FargateStack::Builder::count_resources( $stack->{required_resources} );
}

########################################################################
sub rule {
########################################################################
  my ( $cluster, $role ) = @_;

  return { State => 'ENABLED', Arn => $cluster, RoleArn => $role };
}

subtest 'new stack' => sub {
  %aws = ();
  my $config = config();

  is build( $config, 1 ), 5, 'plan: group, role, policy and two schedules';
  like "@log", qr/\[sync\]\sruns\sfor\sthe\sfirst\stime\sas\ssoon\sas/xsm, 'says that a rate runs at once';
  is scalar( grep {/first\stime/xsm} @log ), 1, 'others do not';

  is build($config), 5, 'apply has the same number';
  is_deeply \@calls,
    [
    'create group my-app',
    "create role $ROLE",
    'put policy SchedulerMyAppPolicy',
    'create schedule report',
    'create schedule sync'
    ],
    'in this order';

  is_deeply $aws{group}->{tags},       { CreatedBy => 'App::FargateStack:my-app' }, 'owner';
  is_deeply $config->{schedule_group}, { name      => 'my-app', arn => $GROUP }, 'group is saved';
  is_deeply $config->{scheduler_role}, { name      => $ROLE, arn => "arn:role/$ROLE", policy_name => 'SchedulerMyAppPolicy' },
    'role is saved';

  is_deeply $aws{roles}->{$ROLE}->{trust}->{Statement},
    [
    { Effect    => 'Allow',
      Principal => { Service => 'scheduler.amazonaws.com' },
      Action    => 'sts:AssumeRole',
      Condition => { StringEquals => { 'aws:SourceAccount' => $ACCOUNT, 'aws:SourceArn' => $GROUP } },
    }
    ],
    'only for the schedules of this stack';

  my $report = $aws{schedules}->{report};
  is $report->{ScheduleExpression},          'cron(0 7 ? * MON-FRI *)', 'schedule';
  is $report->{ScheduleExpressionTimezone},  'UTC',                     'time zone';
  is $report->{State},                       'ENABLED',                 'state';
  is $config->{tasks}->{report}->{schedule}, 'weekdays at 07:00',       'configuration is not changed';

  my $target = $report->{Target};
  is $target->{Arn},                                $CLUSTER,         'cluster';
  is $target->{RoleArn},                            "arn:role/$ROLE", 'role';
  is $target->{EcsParameters}->{TaskDefinitionArn}, 'report:1',       'task definition';
  is_deeply $target->{EcsParameters}->{Tags},
    [ { key => 'App::FargateStack:Schedule', value => 'report' }, { key => 'App::FargateStack:Type', value => 'cron' } ],
    'tags';
  is_deeply $target->{EcsParameters}->{NetworkConfiguration}->{awsvpcConfiguration},
    { Subnets => ['subnet-1'], SecurityGroups => ['sg-1'], AssignPublicIp => 'DISABLED' }, 'network';

  is build( $config, 1 ), 0, 'no changes after that';
};

subtest 'changes' => sub {
  %aws = ();
  my $config = config();
  build($config);

  $aws{schedules}->{report}->{State} = 'DISABLED';
  $aws{schedules}->{report}->{Target}->{RetryPolicy} = { MaximumRetryAttempts => 2 };

  $config->{tasks}->{report}->{schedule} = 'weekdays at 08:00';
  is build( $config, 1 ), 1, 'plan';
  like "@log", qr/\[report\]\shas\schanged:\sScheduleExpression\s/xsm, 'says what';
  like "@log", qr/\[report\]\sis\sdisabled/xsm,                        'and that it does not run';

  is build($config), 1, 'apply';
  is_deeply \@calls, ['update schedule report'], 'without the state';
  is $aws{schedules}->{report}->{ScheduleExpression}, 'cron(0 8 ? * MON-FRI *)', 'changed';
  is $aws{schedules}->{report}->{State},              'DISABLED',                'still disabled';
  is_deeply $aws{schedules}->{report}->{Target}->{RetryPolicy}, { MaximumRetryAttempts => 2 }, 'what somebody else has set';
  is build( $config, 1 ), 0, 'no changes after that';

  # a new task definition has its number after apply only
  is build( $config, 1, changed => 'sync' ), 1, 'plan with a new task definition';
  like "@log", qr/\[sync\]\shas\schanged:\sTarget[.]EcsParameters[.]TaskDefinitionArn/xsm, 'says so';
  $config->{tasks}->{sync}->{arn} = 'sync:2';
  is build($config),                                                          1,        'apply';
  is $aws{schedules}->{sync}->{Target}->{EcsParameters}->{TaskDefinitionArn}, 'sync:2', 'uses it';

  # the policy and the schedule of a new task
  $config->{tasks}->{extra} = { type => 'task', schedule => 'daily at 01:00', arn => 'extra:1' };
  is build( $config, 1 ), 2, 'plan with a new task';
  is build($config),      2, 'apply';
};

subtest 'group' => sub {
  %aws = ( group => { Arn => $GROUP, State => 'ACTIVE', tags => { CreatedBy => 'somebody' } } );
  my $config = config();

  foreach my $dryrun ( 1, 0 ) {
    ok !eval { build( $config, $dryrun ); return 1; }, 'not ours';
    like $EVAL_ERROR, qr/not\screated\sby\sthis\sstack[.]\sSet\sschedule_group[.]name/xsm, 'says what to do';
  }

  %aws = ();
  $config->{schedule_group}->{name} = 'another';
  build($config);
  is $calls[0], 'create group another', 'name of your own';

  # destroy and apply
  %aws    = ( group => { State => 'DELETING', checks => 3 } );
  $config = config();
  is build( $config, 1 ), 5, 'plan does not wait';
  $aws{group} = { State => 'DELETING', checks => 3 };
  build($config);
  is_deeply [ @calls[ 0, 1 ] ], [ 'wait', 'create group my-app' ], 'apply does';

  %aws = ( group => { State => 'DELETING', checks => 99 } );
  ok !eval { build( config() ); return 1; }, 'not forever';
  like $EVAL_ERROR, qr/still\snot\sdeleted/xsm, 'says so';
};

subtest 'not valid' => sub {
  my %invalid = (
    'at(2099-01-01T00:00:00)' => qr/invalid\sschedule/xsm,
    'daily at 7'              => qr/not\sa\sclear\stime/xsm,
  );

  foreach my $schedule ( sort keys %invalid ) {
    %aws = ();
    my $config = config();
    $config->{tasks}->{report}->{schedule} = $schedule;
    ok !eval { build($config); return 1; }, "[$schedule]";
    like $EVAL_ERROR, $invalid{$schedule}, 'says why';
    is_deeply \@calls, [], 'nothing was created';
  }

  my $config = config();
  $config->{app}->{name} = 'my app';
  ok !eval { build($config); return 1; }, 'name of the group';

  ok !eval { build( config(), 0, subnets => { public => ['subnet-1'] } ); return 1; }, 'no private subnet';
  like $EVAL_ERROR, qr/private\ssubnet/xsm, 'says so';
};

subtest 'rule of an older version' => sub {
  my $old_role = { name => 'EventsMyAppRole', arn => 'arn:role/EventsMyAppRole', policy_name => 'EventsMyAppPolicy' };

  my $start = sub {
    %aws = (
      rules => { 'default/report-schedule' => rule( $CLUSTER, $old_role->{arn} ), @_ },
      roles => { EventsMyAppRole           => { EventsMyAppPolicy => {} } }
    );
    return { %{ config() }, events_role => { %{$old_role} } };
  };

  my $config = $start->();

  is build( $config, 1 ), 6, 'plan shows all changes, also the old role';
  like $log[0], qr/rule\sof\s\[report\]\smust\sbe\sdeleted\sfirst/xsm, 'and what comes first';
  like $log[0],
    qr/disable-scheduled-task\sreport\n\s\S+\sdelete-schedule\sreport\n\sapp-fargatestack\sapply/xsm, 'the commands';

  ok !eval { build($config); return 1; }, 'apply stops';
  like $EVAL_ERROR, qr/delete-schedule\sreport/xsm, 'with the commands';
  is_deeply \@calls, [], 'nothing was changed';

  delete $aws{rules}->{'default/report-schedule'};
  is build($config), 6,                             'apply without the rule';
  is $calls[-1],     'delete role EventsMyAppRole', 'the old role last';
  ok !exists $config->{events_role}, 'not in the configuration';
  is build( $config, 1 ), 0, 'no changes after that';

  # on another bus
  $config = $start->( 'mine/sync-schedule' => rule($CLUSTER) );
  $config->{tasks}->{sync}->{event_bus_name} = 'mine';
  build( $config, 1 );
  like $log[0], qr/rule\sof\s\[report\],\s\[sync\]/xsm,         'both';
  like "@log",  qr/\[sync\]\sevent_bus_name\sis\snot\sused/xsm, 'not needed any more';

  # not ours
  $config = $start->( 'default/report-schedule' => rule('arn:cluster/other') );
  is build($config), 6, 'the rule of another stack does not matter';

  # a task that is not in the configuration
  $config = $start->( 'default/old-schedule' => rule( $CLUSTER, $old_role->{arn} ) );
  delete $aws{rules}->{'default/report-schedule'};
  is build( $config, 1 ), 5, 'plan keeps the role';
  is build($config),      5, 'apply too';
  like "@log", qr/EventsMyAppRole\]\sis\snot\sdeleted,\sbecause\sit\sis\sused\sby:\sold-schedule/xsm, 'says why';
  ok $aws{roles}->{EventsMyAppRole}, 'it is still there';

  # a role that we did not create
  $config = $start->();
  %{ $aws{rules} } = ();
  $config->{events_role}->{name} = 'custom';
  is build($config), 5, 'a role of your own';
  like "@log", qr/\[custom\]\sin\sevents_role\sis\snot\sused\sany\smore/xsm, 'is not deleted';
};

########################################################################
# A command, with its error message or what it has changed
########################################################################
sub command {
########################################################################
  my ( $config, $code, %options ) = @_;

  @log   = ();
  @calls = ();

  my $stack = Local::Stack->new( config => $config, dryrun => q{}, %options );

  return eval { $code->($stack); return join q{,}, @calls; } // $EVAL_ERROR;
}

my $ENABLE  = sub { return shift->set_schedule_state(1); };
my $DISABLE = sub { return shift->set_schedule_state(0); };

subtest 'enable and disable' => sub {
  %aws = ();
  my $config = config();
  my @report = ( args => ['report'] );

  like command( $config, $ENABLE, @report ), qr/no\sschedule\sfor\s\[report\][.]\sUse\splan\sand\sapply/xsm, 'before apply';

  build($config);

  is command( $config, $DISABLE, @report, dryrun => '(dryrun)' ), q{}, 'dryrun';
  is command( $config, $DISABLE, @report ), 'report DISABLED', 'disable';
  is command( $config, $DISABLE, @report ), q{},               'nothing to do the second time';
  like "@log", qr/already\s\[DISABLED\]/xsm, 'says so';
  is command( $config, $ENABLE, @report ), 'report ENABLED', 'enable';

  like command( $config, $DISABLE ), qr/\Ausage:.*disable-scheduled-task/xsm, 'there are two';
  like command( $config, $DISABLE, args => ['web'] ),   qr/no\sschedule/xsm, 'not a scheduled task';
  like command( $config, $DISABLE, args => ['other'] ), qr/no\sschedule/xsm, 'not a task';
  ok !exists $config->{tasks}->{other}, 'not added to the configuration';

  delete $config->{tasks}->{sync};
  is command( $config, $DISABLE ), 'report DISABLED', 'only one';

  # a group with our name
  $aws{group}->{tags}->{CreatedBy} = 'somebody';
  like command( $config, $ENABLE, @report ), qr/no\sschedule\sfor/xsm, 'not in the group of somebody else';
};

subtest 'rule of an older version: commands' => sub {
  %aws = ( rules => { 'default/report-schedule' => rule($CLUSTER) } );
  my $config = config();
  my @report = ( args => ['report'] );

  like command( $config, $ENABLE, @report ), qr/rule\sof\s\[report\]\smust\sbe\sdeleted/xsm, 'is not enabled';
  is command( $config, $DISABLE, @report ), 'disable rule report-schedule', 'is disabled';

  my $delete = sub { return shift->App::FargateStack::Builder::_delete_scheduled_task( 0, 'report' ); };
  is command( $config, $delete, dryrun => '(dryrun)' ), q{}, 'dryrun';
  is command( $config, $delete ), 'delete rule report-schedule', 'is deleted';
  ok !$aws{rules}->{'default/report-schedule'}, 'gone';

  $aws{rules}->{'default/report-schedule'} = rule('arn:cluster/other');
  like command( $config, $DISABLE, @report ), qr/no\sschedule/xsm, 'the rule of another stack';
  is command( $config, $delete ), q{}, 'is not deleted';
};

subtest 'task without a schedule' => sub {
  %aws = ();
  my $config = config();
  build($config);

  my $delete = sub { return shift->cmd_delete_schedule; };
  my @sync   = ( args => ['sync'] );

  like command( $config, $delete, args => ['nothing'] ), qr/not\sa\sscheduled\stask,\sand\shas\sno\sschedule/xsm, 'wrong name';

  foreach my $change ( sub { delete $config->{tasks}->{sync}->{schedule} }, sub { delete $config->{tasks}->{sync} } ) {
    $change->();
    my $report = sub { return shift->report_other_schedules; };

    $aws{schedules}->{sync}->{State} = 'ENABLED';
    command( $config, $report );
    like "@log", qr/\[sync\]\sis\snot\sa\sscheduled\stask\sany\smore,\sbut\sits\sschedule\sstill\sruns/xsm, 'plan says so';
    like "@log", qr/disable-scheduled-task\ssync\sand\sdelete-schedule\ssync/xsm,                           'and what to do';
  }

  like command( $config, $delete, @sync ), qr/disable\sscheduled\stask\s\[sync\]\sfirst/xsm, 'not while it runs';
  is command( $config, $DISABLE, @sync ),                               'sync DISABLED',        'disable';
  is command( $config, $delete, @sync, dryrun => '(dryrun)' ),          q{},                    'dryrun';
  is command( $config, $delete, @sync ),                                'delete schedule sync', 'delete';
  is command( $config, sub { return shift->report_other_schedules; } ), q{},                    'done';
  is_deeply \@log, [], 'no message';
};

subtest 'destroy' => sub {
  my $group = sub { return shift->App::FargateStack::Builder::_delete_schedule_group(0); };
  my $task  = sub { return shift->App::FargateStack::Builder::_delete_scheduled_task( 0, 'report' ); };

  my $status = sub {
    my ( $config, $code, %options ) = @_;

    local $App::FargateStack::Builder::TEARDOWN_REPORT = {};
    my $result = command( $config, $code, %options );

    return ( $result,
      map {"$_->{Resource} $_->{Identifier} $_->{Status}"}
      map { values %{$_} } values %{$App::FargateStack::Builder::TEARDOWN_REPORT} );
  };

  %aws = ();
  my $config = config();
  delete $config->{tasks}->{sync}->{schedule};
  build($config);

  like command( $config, $task ), qr/disable\sscheduled\stask\s\[report\]\sfirst/xsm, 'not while it runs';
  $aws{schedules}->{report}->{State} = 'DISABLED';

  is_deeply [ $status->( $config, $task, dryrun => '(dryrun)' ) ], [ q{}, 'Schedule report Proposed' ], 'dryrun';
  is_deeply [ $status->( $config, $task ) ], [ 'delete schedule report', 'Schedule report Removed' ], 'schedule';
  is_deeply [ $status->( $config, $task ) ], [ q{},                      'Schedule report Absent' ],  'the second time';

  is_deeply [ $status->( $config, $group, dryrun => '(dryrun)' ) ], [ q{}, 'Schedule group my-app Proposed' ], 'dryrun';
  ok $config->{schedule_group}, 'configuration is not changed';

  # somebody has added one in the console
  $aws{schedules}->{theirs} = { State => 'ENABLED', Target => { RoleArn => 'arn:role/theirs' } };
  is_deeply [ $status->( $config, $group ) ], [ q{}, 'Schedule group my-app Retained' ], 'group with another schedule';
  ok $aws{schedules}->{theirs}, 'is not deleted';
  delete $aws{schedules}->{theirs};

  # one of a task that is not in the configuration
  $aws{schedules}->{old} = { State => 'DISABLED', Target => { RoleArn => "arn:role/$ROLE" } };
  is command( $config, $group ), 'delete schedule old,delete group my-app', 'our own schedules, then the group';
  ok !$config->{schedule_group}, 'not in the configuration';
  is command( $config, $group ), q{}, 'nothing to do the second time';

  $config->{schedule_group} = { name => 'my-own', arn => $GROUP };
  is_deeply [ $status->( $config, $group ) ], [ q{}, 'Schedule group my-own Absent' ], 'already deleted';
  is_deeply $config->{schedule_group}, { name => 'my-own' }, 'keeps a name of your own';

  %aws = ( group => { Arn => $GROUP, State => 'ACTIVE', tags => { CreatedBy => 'somebody' } } );
  is_deeply [ $status->( $config, $group ) ], [ q{}, 'Schedule group my-own Retained' ], 'group of somebody else';
};

done_testing;
