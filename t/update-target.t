#!/usr/bin/env perl

use strict;
use warnings;

use App::FargateStack;
use English qw(-no_match_vars);
use Test::More;

my $prefix = 'arn:aws:ecs:us-east-1:123456789012:task-definition';

{
  package Local::ECS;

  sub list_task_definitions {
    my ( $self, @args ) = @_;

    $self->{args} = \@args;

    return $self->{definitions};
  }

  sub register_task_definition { die 'unexpected task registration'; }
  sub describe_task_definition { return; }
  sub check_result { return 1; }
}

{
  package Local::Scheduler;

  sub update_schedule {
    my ( $self, %args ) = @_;

    push @{ $self->{updates} }, \%args;
    $self->{schedule}->{Target} = $args{target}
      if !$self->{fail};

    return;
  }

  sub check_result {
    my ($self) = @_;

    die 'simulated target failure'
      if $self->{fail};

    return 1;
  }
}

{
  package Local::Stack;

  use parent qw(App::FargateStack);

  sub new {
    my ( $class, %args ) = @_;

    return bless {
      config => { tasks => { worker => {
        type => 'task', family => 'example', schedule => 'rate(1 minute)', arn => "$prefix/example:2",
      } } },
      ecs => bless( { definitions => [ "$prefix/example:2", "$prefix/example:10", "$prefix/example-other:99" ] }, 'Local::ECS' ),
      scheduler => bless( {
        updates => [],
        schedule => { State => 'DISABLED', Target => { Arn => 'cluster-arn', RoleArn => 'role-arn',
          EcsParameters => { TaskDefinitionArn => "$prefix/example:2", TaskCount => 3 },
          Input => '{}',
        } },
      }, 'Local::Scheduler' ),
      saved => 0,
      %args,
    }, $class;
  }

  sub get_config { return shift->{config}; }
  sub get_args { return @{ shift->{args} // [] }; }
  sub fetch_ecs { return shift->{ecs}; }
  sub fetch_scheduler { return shift->{scheduler}; }
  sub find_schedule { return shift->{scheduler}->{schedule}; }
  sub has_old_rule { return shift->{rule}; }
  sub schedule_group_name { return 'my-app'; }
  sub get_skip_register { return shift->{skip_register}; }
  sub get_dryrun { return shift->{dryrun}; }
  sub get_force { return; }
  sub log_info { return; }

  sub update_config {
    my ($self) = @_;

    ++$self->{saved};

    return;
  }

  sub common_args {
    my ( $self, @keys ) = @_;

    my %args = ( tasks => $self->{config}->{tasks}, dryrun => $self->{dryrun} // q{} );

    return @args{@keys};
  }
}

subtest 'latest active revision' => sub {
  my $stack = Local::Stack->new;

  is $stack->cmd_update_target, 0, 'update without generated task definition file';
  is_deeply $stack->{ecs}->{args}, [qw(example taskDefinitionArns ACTIVE)], 'active revisions of configured family';
  is_deeply $stack->{scheduler}->{updates}, [
    { group_name => 'my-app', name => 'worker', target => { Arn => 'cluster-arn', RoleArn => 'role-arn',
      EcsParameters => { TaskDefinitionArn => "$prefix/example:10", TaskCount => 3 },
      Input => '{}',
    } },
  ], 'latest numerical revision selected without changing other settings';
  is $stack->{config}->{tasks}->{worker}->{arn}, "$prefix/example:10", 'recorded ARN updated';
  is $stack->{saved}, 1, 'config saved after target update';

  is $stack->cmd_update_target, 0, 'repeat succeeds';
  is scalar @{ $stack->{scheduler}->{updates} }, 1, 'no redundant target update';
  is $stack->{saved}, 1, 'no redundant config save';

  $stack = Local::Stack->new( skip_register => 1 );

  is $stack->cmd_register_task_definition, 0, 'legacy skip-register path';
  is $stack->{saved}, 1, 'legacy path updates ARN';
};

subtest 'preview and failures' => sub {
  my $stack = Local::Stack->new( dryrun => 1 );

  is $stack->cmd_update_target, 0, 'preview succeeds';
  is_deeply $stack->{scheduler}->{updates}, [], 'no target mutation in preview';
  is $stack->{config}->{tasks}->{worker}->{arn}, "$prefix/example:2", 'config ARN unchanged';
  is $stack->{saved}, 0, 'preview does not save config';

  $stack = Local::Stack->new;
  $stack->{scheduler}->{fail} = 1;

  eval { $stack->cmd_update_target; };

  like $EVAL_ERROR, qr/simulated\starget\sfailure/xsm, 'target failure propagated';
  is $stack->{config}->{tasks}->{worker}->{arn}, "$prefix/example:2", 'failed update leaves config unchanged';
  is $stack->{saved}, 0, 'failed update does not save';

  $stack = Local::Stack->new;
  $stack->{scheduler}->{schedule} = undef;
  eval { $stack->cmd_update_target; };

  like $EVAL_ERROR, qr/no\sschedule\sfor\s\[worker\][.]\sUse\splan\sand\sapply/xsm, 'missing schedule instructs provisioning';

  $stack->{rule} = 1;
  eval { $stack->cmd_update_target; };
  like $EVAL_ERROR, qr/rule\sof\s\[worker\]\smust\sbe\sdeleted/xsm, 'rule of an older version';
  is_deeply $stack->{scheduler}->{updates}, [], 'no target created';

  $stack = Local::Stack->new;
  $stack->{ecs}->{definitions} = ["$prefix/example-other:99"];
  eval { $stack->cmd_update_target; };

  like $EVAL_ERROR, qr/no\sactive\stask\sdefinition/xsm, 'no exact active revision rejected';
  is_deeply $stack->{scheduler}->{updates}, [], 'no update with missing definition';

  $stack = Local::Stack->new( args => ['unknown'] );
  eval { $stack->cmd_update_target; };

  like $EVAL_ERROR, qr/specify\sa\sconfigured\sscheduled\stask/xsm, 'unknown task rejected rather than defaulted';
};

done_testing;

1;
