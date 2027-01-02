#!/usr/bin/env perl

# Lists in a policy have no order. And all scheduled tasks must be in it.

use strict;
use warnings;

use App::FargateStack;
use App::FargateStack::Builder::SQSQueue;
use App::FargateStack::Builder::Utils qw(same_policy);
use Test::More;

{

  package Local::Stack;

  use parent -norequire, qw(App::FargateStack);

  sub new           { my ( $class, %options ) = @_; return bless {%options}, $class; }
  sub get_config    { return shift->{config}; }
  sub get_region    { return 'us-east-1'; }
  sub get_account   { return '123456789012'; }
  sub get_cache     { return q{}; }
  sub get_dryrun    { return q{}; }
  sub set__var_pool { return; }
}

########################################################################
sub policy {
########################################################################
  my (%statement) = @_;

  return { Version => '2012-10-17', Statement => [ { Sid => 'one', Effect => 'Allow', %statement }, { Sid => 'two' } ] };
}

subtest 'same policy' => sub {
  my $policy = policy( Action => [qw(a b c)], Resource => [qw(x y)] );

  ok same_policy( $policy,  policy( Action => [qw(c a b)], Resource => [qw(y x)] ) ), 'another order';
  ok !same_policy( $policy, policy( Action => [qw(a b)],   Resource => [qw(x y)] ) ), 'action removed';
  ok !same_policy( $policy, policy( Action => [qw(a b d)], Resource => [qw(x y)] ) ), 'another action';
  ok !same_policy( $policy, policy( Action => [qw(a b c)], Resource => 'x' ) ),       'another resource';
  ok !same_policy( $policy, { %{$policy}, Statement => [ $policy->{Statement}->[0] ] } ), 'statement removed';
  ok same_policy(
    policy( Condition => { ArnLike => { 'ecs:cluster' => 'c' } } ),
    policy( Condition => { ArnLike => { 'ecs:cluster' => 'c' } } )
    ),
    'condition';
  ok !same_policy(
    policy( Condition => { ArnLike => { 'ecs:cluster' => 'c' } } ),
    policy( Condition => { ArnLike => { 'ecs:cluster' => 'd' } } )
    ),
    'another condition';
  is_deeply $policy->{Statement}->[0]->{Action}, [qw(a b c)], 'not changed by comparing it';
};

subtest 'queue' => sub {
  my $statement = App::FargateStack::Builder::SQSQueue::create_iam_permissions( 'sid', { arn => 'arn:queue' } );

  cmp_ok scalar @{ $statement->{Action} }, '>', 1, 'more than one action';
  is_deeply $statement->{Action}, [ sort @{ $statement->{Action} } ], 'always in the same order';
};

subtest 'scheduled tasks' => sub {
  my $stack = Local::Stack->new(
    config => {
      cluster   => { name => 'demo' },
      role      => { arn  => 'arn:execution' },
      task_role => { arn  => 'arn:task' },
      tasks     => {
        web    => { type => 'daemon' },
        report => { type => 'task', schedule => 'daily at 02:00', family => 'report-family' },
        backup => { type => 'task', schedule => 'daily at 03:00' },
        clean  => { type => 'task', schedule => 'daily at 04:00' },
      },
    }
  );

  is_deeply [ $stack->scheduled_tasks ], [qw(backup clean report)], 'all of them';
  ok $stack->has_events, 'has some';

  my ($run_task) = grep { $_->{Action} eq 'ecs:RunTask' } $stack->add_events_policy;
  is_deeply $run_task->{Resource},
    [ map {"arn:aws:ecs:us-east-1:123456789012:task-definition/$_:*"} qw(backup clean report-family) ], 'may start all of them';

  delete $stack->{config}->{tasks}->{$_}->{schedule} foreach qw(backup clean report);
  ok !$stack->has_events, 'none';
};

done_testing;
