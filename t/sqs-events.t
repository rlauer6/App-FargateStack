#!/usr/bin/env perl

use strict;
use warnings;

use App::SQS;
use App::Events;
use English qw(-no_match_vars);
use JSON;
use Test::More;

my $url = 'https://sqs.us-east-1.amazonaws.com/123456789012/example';
my $arn = 'arn:aws:sqs:us-east-1:123456789012:example';
my $dlq = "$arn-dlq";
my $schedule = 'rate(5 minutes)';

my @calls;
my %response = (
  GetQueueUrl        => { QueueUrl => $url },
  GetQueueAttributes => { Attributes => { QueueArn => $arn } },
  CreateQueue        => { QueueUrl => $url },
  SetQueueAttributes => {},
  ListQueueTags => { Tags => { CreatedBy => 'example' } },
  ListDeadLetterSourceQueues => { queueUrls => [] },
  DeleteQueue => {},
  ListRuleNamesByTarget => { RuleNames => ['example'] },
  DescribeRule       => { Name => 'example', State => 'ENABLED', ScheduleExpression => $schedule },
  ListTargetsByRule  => { Targets => [ { Id => 'example' } ] },
  RemoveTargets      => { FailedEntryCount => 0 },
  DisableRule        => {},
  DeleteRule         => {},
);

########################################################################
sub respond {
########################################################################
  my ( $operation, $parameters ) = @_;

  push @calls, [ $operation, $parameters ];

  my $result = $response{$operation};

  die $result
    if !ref $result;

  return $result;
}

{
  no warnings qw(redefine once);

  local *Amazon::Credentials::new = sub { return bless {}, shift; };
  local *Amazon::API::SQS::new = sub { return bless {}, shift; };
  local *Amazon::API::EventBridge::new = sub { return bless {}, shift; };

  local *Amazon::API::SQS::GetQueueUrl        = sub { return respond( 'GetQueueUrl', $_[1] ); };
  local *Amazon::API::SQS::GetQueueAttributes = sub { return respond( 'GetQueueAttributes', $_[1] ); };
  local *Amazon::API::SQS::CreateQueue        = sub { return respond( 'CreateQueue', $_[1] ); };
  local *Amazon::API::SQS::ListQueueTags = sub { return respond( 'ListQueueTags', $_[1] ); };
  local *Amazon::API::SQS::ListDeadLetterSourceQueues = sub { return respond( 'ListDeadLetterSourceQueues', $_[1] ); };
  local *Amazon::API::SQS::DeleteQueue = sub { return respond( 'DeleteQueue', $_[1] ); };
  local *Amazon::API::SQS::SetQueueAttributes = sub { return respond( 'SetQueueAttributes', $_[1] ); };

  local *Amazon::API::EventBridge::ListRuleNamesByTarget = sub { return respond( 'ListRuleNamesByTarget', $_[1] ); };
  local *Amazon::API::EventBridge::DescribeRule      = sub { return respond( 'DescribeRule', $_[1] ); };
  local *Amazon::API::EventBridge::ListTargetsByRule = sub { return respond( 'ListTargetsByRule', $_[1] ); };
  local *Amazon::API::EventBridge::RemoveTargets     = sub { return respond( 'RemoveTargets', $_[1] ); };
  local *Amazon::API::EventBridge::DisableRule       = sub { return respond( 'DisableRule', $_[1] ); };
  local *Amazon::API::EventBridge::DeleteRule        = sub { return respond( 'DeleteRule', $_[1] ); };

  local *App::SQS::execute = sub { die 'unexpected AWS CLI invocation'; };
  local *App::Events::execute = sub { die 'unexpected AWS CLI invocation'; };

  my $sqs = App::SQS->new( profile => 'sandbox', region => 'us-east-1', name => 'example' );
  my $events = App::Events->new( profile => 'sandbox', region => 'us-east-1' );

  subtest 'queue discovery and creation' => sub {
    is $sqs->queue_exists('example'), $url, 'existing URL';
    is_deeply $calls[-1], [ GetQueueUrl => { QueueName => 'example' } ], 'queue name';
    is $sqs->get_queue_arn($url), $arn, 'queue ARN';
    is_deeply $calls[-1], [ GetQueueAttributes => { QueueUrl => $url, AttributeNames => ['QueueArn'] } ], 'ARN request';

    $sqs->get_queue_attributes( queue_url => $url );
    is_deeply $calls[-1]->[1]->{AttributeNames}, ['All'], 'default attributes';

    is_deeply $sqs->create_queue( { name => 'example' } ), { QueueUrl => $url }, 'existing queue reused';
    is $calls[-1]->[0], 'GetQueueUrl', 'existing queue not created';

    $response{GetQueueUrl} = "AWS.SimpleQueueService.NonExistentQueue\n";
    ok !defined $sqs->queue_exists('example'), 'missing queue';

    is_deeply $sqs->create_queue(
      { name => 'example', visibility_timeout => 60, max_receive_count => 3, dlq => { arn => $dlq } },
      { CreatedBy => 'example' },
    ), { QueueUrl => $url }, 'create queue';

    my $attributes = $calls[-1]->[1]->{Attributes};
    is $calls[-1]->[0], 'CreateQueue', 'native creation';
    is_deeply $calls[-1]->[1]->{tags}, { CreatedBy => 'example' }, 'tags included in create request';
    is $attributes->{VisibilityTimeout}, '60', 'configured visibility';
    is_deeply decode_json( $attributes->{RedrivePolicy} ),
      { deadLetterTargetArn => $dlq, maxReceiveCount => '3' }, 'serialized redrive policy';
    like encode_json($attributes), qr/"VisibilityTimeout":"60"/sm, 'attribute value is a string';

    my $policy = { deadLetterTargetArn => $dlq, maxReceiveCount => '3' };
    $sqs->set_attributes( $url, { RedrivePolicy => $policy, DelaySeconds => 0 } );
    is_deeply decode_json( $calls[-1]->[1]->{Attributes}->{RedrivePolicy} ), $policy, 'nested attribute encoded';
    $sqs->set_attributes( $url, { RedrivePolicy => encode_json($policy) } );
    is_deeply decode_json( $calls[-1]->[1]->{Attributes}->{RedrivePolicy} ), $policy, 'encoded policy preserved';

    $response{GetQueueUrl} = "AccessDeniedException\n";
    eval { $sqs->create_queue( { name => 'example' } ); };
    like $EVAL_ERROR, qr/AccessDeniedException/sm, 'authorization failure propagated';
    is $calls[-1]->[0], 'GetQueueUrl', 'no creation after lookup failure';
  };

  subtest 'queue teardown requests' => sub {
    is_deeply $sqs->list_queue_tags($url), { CreatedBy => 'example' }, 'queue tags';
    is_deeply $calls[-1], [ ListQueueTags => { QueueUrl => $url } ], 'tag lookup';
    is_deeply $sqs->list_dead_letter_source_queues($url), { queueUrls => [] }, 'source queues';
    is_deeply $calls[-1], [ ListDeadLetterSourceQueues => { QueueUrl => $url, MaxResults => 1000 } ], 'bounded source request';
    is_deeply $sqs->delete_queue($url), {}, 'queue deletion';
    is_deeply $calls[-1], [ DeleteQueue => { QueueUrl => $url } ], 'native delete';
  };

  subtest 'event rule and target requests' => sub {
    is $events->get_event_bus_name, 'default', 'default bus';
    $events->set_event_bus_name('custom');

    is $events->describe_rule('example')->{State}, 'ENABLED', 'rule state';
    is_deeply $calls[-1], [ DescribeRule => { Name => 'example', EventBusName => 'custom' } ], 'describe on bus';

    is_deeply $events->target_exists('example'), { Id => 'example' }, 'target lookup';
    $response{ListTargetsByRule} = { Targets => [ { Id => 'unrelated' }, { Id => 'example' } ] };
    is_deeply $events->target_exists( 'example', 'example' ), { Id => 'example' }, 'select exact target';
    ok !defined $events->target_exists( 'example', 'missing' ), 'missing target ID';
    ok $events->remove_targets( 'example', 'example' ), 'remove target';
    is_deeply $calls[-1], [ RemoveTargets => { Rule => 'example', EventBusName => 'custom', Ids => ['example'] } ], 'target ID array';

    ok $events->disable_rule('example'), 'disable rule';
    ok $events->delete_rule('example'), 'delete rule';
    is_deeply $calls[-1], [ DeleteRule => { Name => 'example', EventBusName => 'custom' } ], 'delete on bus';
    is_deeply $events->list_rules_by_target('arn:cluster'), ['example'], 'rules of a cluster';
    is_deeply $calls[-1], [ ListRuleNamesByTarget => { TargetArn => 'arn:cluster', EventBusName => 'custom' } ], 'by ARN';
  };

  subtest 'event failures' => sub {
    $response{ListTargetsByRule} = "ResourceNotFoundException\n";
    ok !defined $events->target_exists('example'), 'missing rule allowed';
    $response{ListTargetsByRule} = "AccessDeniedException\n";
    eval { $events->target_exists('example'); };
    like $EVAL_ERROR, qr/AccessDeniedException/sm, 'permission failure not treated as absence';

    my $failed = { FailedEntryCount => 1, FailedEntries => [{ TargetId => 'example', ErrorCode => 'InternalException' }] };
    $response{RemoveTargets} = $failed;

    ok !defined $events->remove_targets( 'example', 'example' ), 'partial remove failure';
    like $events->get_error, qr/InternalException/sm, 'entry error retained';
    is $events->get_last_result, q{}, 'no successful result';
    eval { $events->check_result; };
    like $EVAL_ERROR, qr/InternalException/sm, 'partial failure propagated';
  };
}

done_testing;

1;
