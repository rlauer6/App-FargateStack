#!/usr/bin/env perl

use strict;
use warnings;

use App::Scheduler;
use English qw(-no_match_vars);
use JSON;
use Test::More;

my $GROUP     = 'my-app';
my $GROUP_ARN = 'arn:aws:scheduler:us-east-1:123456789012:schedule-group/my-app';
my $ARN       = 'arn:aws:scheduler:us-east-1:123456789012:schedule/my-app/job';

# as Amazon::API shows them, with the type of the error only in a header
my $NOT_FOUND = qq{API ERROR(404): Amazon::API::Scheduler->GetSchedule\n{"Message":"Schedule job does not exist."}\n};
my $NOT_READY
  = 'API ERROR(400): {"Message":"The execution role you provide must allow AWS EventBridge Scheduler to assume the role."}';

my $target = {
  Arn           => 'arn:aws:ecs:us-east-1:123456789012:cluster/demo',
  RoleArn       => 'arn:aws:iam::123456789012:role/Scheduler',
  EcsParameters => { TaskDefinitionArn => 'job:1', EnableExecuteCommand => JSON::false },
};

my %schedule = (
  Arn                => $ARN,
  Name               => 'job',
  GroupName          => $GROUP,
  CreationDate       => '1798900000.123',
  Description        => 'added in the console',
  FlexibleTimeWindow => { Mode => 'FLEXIBLE', MaximumWindowInMinutes => 5 },
  KmsKeyArn          => undef,
  ScheduleExpression => 'rate(1 day)',
  State              => 'DISABLED',
  Target             => $target,
);

my ( @calls, @delays, %response );

{
  no warnings qw(redefine once);

  *Amazon::Credentials::new    = sub { return bless {}, shift; };
  *Amazon::API::Scheduler::new = sub { return bless {}, shift; };
  *App::Scheduler::execute     = sub { die 'unexpected AWS CLI invocation'; };

  *App::Scheduler::_role_retry_wait = sub { return push @delays, $_[1]; };

  foreach my $operation (
    qw(
    CreateSchedule CreateScheduleGroup DeleteSchedule DeleteScheduleGroup GetSchedule GetScheduleGroup
    ListScheduleGroups ListSchedules ListTagsForResource UpdateSchedule)
  ) {
    no strict 'refs'; ## no critic
    *{"Amazon::API::Scheduler::$operation"} = sub {
      push @calls, [ $operation => $_[1] ];

      # a list is one answer after the other
      my $result = $response{$operation};
      $result = shift @{$result}
        if ref $result eq 'ARRAY';

      die $result
        if !ref $result;

      return $result;
    };
  }
}

my $scheduler = App::Scheduler->new( profile => 'sandbox', region => 'us-east-1' );

########################################################################
sub answers {
########################################################################
  %response = @_;
  @calls    = ();
  @delays   = ();

  return;
}

subtest 'groups' => sub {
  answers(
    CreateScheduleGroup => { ScheduleGroupArn => $GROUP_ARN },
    GetScheduleGroup    => { Arn              => $GROUP_ARN, State => 'ACTIVE' },
    ListTagsForResource => { Tags             => [ { Key  => 'CreatedBy', Value => 'me' }, { Key => 'App', Value => 'x' } ] },
    ListSchedules       => { Schedules        => [ { Name => 'job' } ] },
    DeleteScheduleGroup => {},
    ListScheduleGroups  => { ScheduleGroups => [ { Name => 'default' } ] },
  );

  is $scheduler->create_schedule_group( $GROUP, { b => 2, a => 1 } ), $GROUP_ARN, 'create';
  is_deeply $calls[-1]->[1], { Name => $GROUP, Tags => [ { Key => 'a', Value => 1 }, { Key => 'b', Value => 2 } ] }, 'tags';

  $scheduler->create_schedule_group($GROUP);
  is_deeply $calls[-1]->[1], { Name => $GROUP }, 'no tags';

  is $scheduler->get_schedule_group( $GROUP, 'State' ), 'ACTIVE', 'state';
  is_deeply $scheduler->get_schedule_group_tags($GROUP_ARN), { CreatedBy => 'me', App => 'x' }, 'tags as a hash';
  is_deeply $calls[-1],                               [ ListTagsForResource => { ResourceArn => $GROUP_ARN } ], 'by ARN';
  is_deeply $scheduler->list_schedules($GROUP),       [ { Name => 'job' } ],                                    'schedules';
  is_deeply $calls[-1]->[1], { GroupName => $GROUP }, 'of this group only';
  is_deeply $scheduler->list_schedule_groups,         [ { Name => 'default' } ], 'all groups';
  ok $scheduler->delete_schedule_group($GROUP), 'delete';

  answers( ListTagsForResource => 'AccessDeniedException' );
  ok !defined $scheduler->get_schedule_group_tags($GROUP_ARN), 'not an empty list if it failed';
  like $scheduler->get_error, qr/AccessDenied/xsm, 'error';
};

subtest 'not found' => sub {
  foreach my $error ( $NOT_FOUND, 'ResourceNotFoundException' ) {
    answers( GetSchedule => $error );
    ok !defined $scheduler->get_schedule( $GROUP, 'job' ),                                    'no schedule';
    ok !$scheduler->check_result( message => 'failed', regexp => App::Scheduler->not_found ), 'is not an error';
  }

  answers( GetSchedule => 'API ERROR(403): AccessDeniedException' );
  $scheduler->get_schedule( $GROUP, 'job' );
  ok !eval { $scheduler->check_result( message => 'failed', regexp => App::Scheduler->not_found ); }, 'others are';
};

subtest 'create' => sub {
  answers( CreateSchedule => { ScheduleArn => $ARN } );

  my %args = ( group_name => $GROUP, name => 'job', schedule => 'cron(0 7 ? * MON-FRI *)', target => $target, state => 1 );

  is $scheduler->create_schedule( %args, timezone => 'America/New_York' ), $ARN, 'ARN';
  is_deeply \@calls,
    [
    [ CreateSchedule => {
        GroupName                  => $GROUP,
        Name                       => 'job',
        ScheduleExpression         => 'cron(0 7 ? * MON-FRI *)',
        ScheduleExpressionTimezone => 'America/New_York',
        State                      => 'ENABLED',
        FlexibleTimeWindow         => { Mode => 'OFF' },
        Target                     => $target,
      }
    ]
    ],
    'request';

  $scheduler->create_schedule( %args, state => 0 );
  is $calls[-1]->[1]->{State}, 'DISABLED', 'disabled';
  ok !exists $calls[-1]->[1]->{ScheduleExpressionTimezone}, 'UTC';

  answers( CreateSchedule => [ $NOT_READY, $NOT_READY, { ScheduleArn => $ARN } ] );
  is $scheduler->create_schedule(%args), $ARN, 'waits for a new role';
  is_deeply \@delays, [ 5, 10 ], 'longer each time';

  answers( CreateSchedule => $NOT_READY );
  ok !defined $scheduler->create_schedule(%args), 'not forever';
  is scalar(@calls), 5, 'number of attempts';
  like $scheduler->get_error, qr/assume\sthe\srole/xsm, 'error';

  answers( CreateSchedule => 'API ERROR(400): ValidationException' );
  $scheduler->create_schedule(%args);
  is scalar(@calls), 1, 'other errors are not repeated';

  ok !eval { $scheduler->create_schedule( name => 'job' ); }, 'group is required';
};

subtest 'update' => sub {
  my %same = (
    Name               => 'job',
    GroupName          => $GROUP,
    Description        => 'added in the console',
    FlexibleTimeWindow => $schedule{FlexibleTimeWindow},
    ScheduleExpression => 'rate(1 day)',
    Target             => $target,
  );

  answers( GetSchedule => {%schedule}, UpdateSchedule => { ScheduleArn => $ARN } );

  is $scheduler->update_schedule( group_name => $GROUP, name => 'job', schedule => 'rate(2 days)' ), $ARN, 'ARN';
  is_deeply \@calls,
    [
    [ GetSchedule    => { GroupName => $GROUP, Name => 'job' } ],
    [ UpdateSchedule => { %same, State => 'DISABLED', ScheduleExpression => 'rate(2 days)' } ]
    ],
    'keeps the rest, and is still disabled';

  $scheduler->enable_schedule( $GROUP, 'job' );
  is_deeply $calls[-1]->[1], { %same, State => 'ENABLED' }, 'enable changes nothing else';

  $response{GetSchedule} = { %schedule, State => 'ENABLED' };
  $scheduler->disable_schedule( $GROUP, 'job' );
  is_deeply $calls[-1]->[1], { %same, State => 'DISABLED' }, 'disable neither';

  answers( GetSchedule => $NOT_FOUND );
  ok !defined $scheduler->enable_schedule( $GROUP, 'job' ), 'does not exist';
  is scalar(@calls), 1, 'not created';
};

subtest 'delete' => sub {
  answers( DeleteSchedule => {} );
  ok $scheduler->delete_schedule( $GROUP, 'job' ), 'delete';
  is_deeply $calls[-1], [ DeleteSchedule => { GroupName => $GROUP, Name => 'job' } ], 'in this group';
};

done_testing;
