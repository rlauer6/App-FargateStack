#!/usr/bin/env perl

use strict;
use warnings;

use App::FargateStack;
use English qw(-no_match_vars);
use Test::More;

{
  package Local::ECR;

  sub get_latest_image {
    my ( $self, $image ) = @_;

    push @{ $self->{calls} }, $image;

    return { imageDigest => $self->{digest} };
  }
}

{
  package Local::ECS;

  sub list_task_definitions {
    return ['arn:aws:ecs:us-east-1:123456789012:task-definition/worker:1'];
  }

  sub check_result { return; }

  sub register_task_definition {
    my ($self) = @_;

    ++$self->{calls};

    return { taskDefinition => { taskDefinitionArn => 'arn:aws:ecs:us-east-1:123456789012:task-definition/worker:2' } };
  }
}

{
  package Local::Stack;

  use parent qw(App::FargateStack);

  sub new {
    my ( $class, %options ) = @_;

    return bless {
      tasks => {
        worker => {
          image        => 'team/worker:1.2.3',
          family       => 'worker',
          image_digest => 'sha256:previous',
        },
      },
      ecr => bless( { digest => 'sha256:versioned', calls => [] }, 'Local::ECR' ),
      ecs => bless( { calls => 0 }, 'Local::ECS' ),
      %options,
    }, $class;
  }

  sub common_args {
    my ( $self, @keys ) = @_;

    return @{$self}{@keys};
  }

  sub fetch_ecr              { return shift->{ecr}; }
  sub get_ecs                { return shift->{ecs}; }
  sub get_logger             { return shift; }
  sub get_force              { return shift->{force}; }
  sub taskdef_has_changed    { return shift->{changed}; }
  sub inc_required_resources { return; }
  sub inc_existing_resources { return; }
  sub log_warn               { return; }
  sub log_info               { return; }
  sub log_error              { return; }
  sub error                  { return; }
}

subtest 'configured image alignment' => sub {
  my $stack = Local::Stack->new;
  my $task  = $stack->{tasks}->{worker};

  is_deeply $stack->get_latest_image('worker'), { imageDigest => 'sha256:versioned' }, 'resolved configured image';
  is_deeply $stack->{ecr}->{calls}, ['team/worker:1.2.3'], 'full image reference passed to ECR';

  $task->{image_digest} = 'sha256:versioned';

  ok $stack->check_latest_image('worker'), 'matching digest accepted';

  $stack->{ecr}->{digest} = 'sha256:new';

  eval { $stack->check_latest_image('worker'); };

  ok $EVAL_ERROR, 'changed digest rejected';

  $stack->{force} = 1;

  ok $stack->check_latest_image('worker'), 'force retains existing override';
};

subtest 'record digest on registration' => sub {
  my $stack = Local::Stack->new;
  my $task  = $stack->{tasks}->{worker};
  my $ecs   = $stack->{ecs};

  $stack->{changed} = 1;
  $stack->{dryrun}  = 1;

  $stack->register_task_definition('worker');

  is $ecs->{calls}, 0, 'plan does not register';
  is $task->{image_digest}, 'sha256:previous', 'plan preserves recorded digest';

  $stack->{dryrun} = 0;
  $stack->register_task_definition('worker');

  is $ecs->{calls}, 1, 'new revision registered';
  is $task->{image_digest}, 'sha256:versioned', 'new revision records configured image digest';
  is_deeply $stack->{ecr}->{calls}, ['team/worker:1.2.3'], 'registered image resolved';

  $stack->{changed}      = 0;
  $stack->{ecr}->{digest} = 'sha256:new';

  $stack->register_task_definition('worker');

  is $ecs->{calls}, 1, 'unchanged task definition not registered';
  is $task->{image_digest}, 'sha256:versioned', 'unchanged revision preserves recorded digest';

  $stack->{changed}       = 1;
  $stack->{ecr}->{digest} = undef;
  $stack->register_task_definition('worker');

  is $task->{image_digest}, 'sha256:versioned', 'failed lookup preserves recorded digest';
};

done_testing;

1;
