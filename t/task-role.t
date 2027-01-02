#!/usr/bin/env perl

# A task with policies has a role with exactly these

use strict;
use warnings;

use App::FargateStack;
use App::FargateStack::Builder;
use English qw(-no_match_vars);
use Test::More;

our ( %aws, @calls, @log );

my $ACCOUNT = '123456789012';
my $DATA    = "arn:aws:iam::$ACCOUNT:policy/CustomerDataAccess";

{

  package Local::IAM;

  sub new { return bless {}, shift; }

  sub get_error { return shift->{error}; }

  sub check_result {
    my ( $self, @args ) = @_;

    my ($args) = ref $args[0] ? @args : ();
    pop @args
      if @args % 2;
    my %args  = $args ? %{$args} : @args;
    my $error = delete $self->{error};

    return 1
      if !$error;
    return 0
      if $args{regexp} && $error =~ $args{regexp};
    die sprintf "%s\n%s\n", $args{message}, $error;
  }

  sub _missing { my ($self) = @_; $self->{error} = 'NoSuchEntity'; return; }

  sub role_exists {
    my ( $self, $name ) = @_;
    return $main::aws{roles}->{$name} ? { Role => { Arn => "arn:aws:iam::$ACCOUNT:role/$name" } } : $self->_missing;
  }

  sub create_role {
    my ( $self, $name ) = @_;
    push @main::calls, "create $name";
    $main::aws{roles}->{$name} = { inline => {}, attached => [] };
    return "arn:aws:iam::$ACCOUNT:role/$name";
  }

  sub delete_role {
    my ( $self, $name ) = @_;
    push @main::calls, "delete $name";
    my $role = delete $main::aws{roles}->{$name};
    die "DeleteConflict $name\n"
      if %{ $role->{inline} } || @{ $role->{attached} };
    return {};
  }

  sub get_role_policy {
    my ( $self, $name, $policy ) = @_;
    return ( $main::aws{roles}->{$name} // {} )->{inline}->{$policy} // $self->_missing;
  }

  sub put_role_policy {
    my ( $self, %args ) = @_;
    push @main::calls, "put $args{policy_name}";
    $main::aws{roles}->{ $args{role_name} }->{inline}->{ $args{policy_name} } = $args{policy};
    return {};
  }

  sub delete_role_policy {
    my ( $self, $name, $policy ) = @_;
    return delete $main::aws{roles}->{$name}->{inline}->{$policy} ? {} : $self->_missing;
  }

  sub get_policy { my ( $self, $arn ) = @_; return $arn =~ /missing/xsm ? $self->_missing : { Arn => $arn }; }

  sub attached_policies {
    my ( $self, $name ) = @_;
    return @{ ( $main::aws{roles}->{$name} // {} )->{attached} // [] };
  }

  sub attach_role_policy {
    my ( $self, $name, $arn ) = @_;
    push @main::calls,                                "attach to $name";
    push @{ $main::aws{roles}->{$name}->{attached} }, $arn;
    return {};
  }

  sub detach_role_policy {
    my ( $self, $name, $arn ) = @_;
    my $role = $main::aws{roles}->{$name};
    $role->{attached} = [ grep { $_ ne $arn } @{ $role->{attached} } ];
    return {};
  }

  package Local::Secrets;

  sub new             { return bless {}, shift; }
  sub check_result    { return 1; }
  sub find_secret_arn { my ( $self, $path ) = @_; return "arn:secret:$path"; }

  package Local::Stack;

  use parent -norequire, qw(App::FargateStack);

  sub new                      { my ( $class, %options ) = @_; return bless {%options}, $class; }
  sub get                      { my ( $self, $name ) = @_; return $self->{$name}; }
  sub set                      { my ( $self, $name, $value ) = @_; return $self->{$name} = $value; }
  sub get_config               { return shift->{config}; }
  sub get_dryrun               { return shift->{dryrun}; }
  sub get_cache                { return q{}; }
  sub get_region               { return 'us-east-1'; }
  sub get_account              { return $ACCOUNT; }
  sub get_force                { return 1; }
  sub get_confirm_all          { return 0; }
  sub get_purge_config         { return 0; }
  sub set__var_pool            { return; }
  sub get_secrets              { return shift->{secrets}; }
  sub set_secrets              { my ( $self, $value ) = @_; return $self->{secrets} = $value; }
  sub get_task_secrets         { return shift->{task_secrets}; }
  sub set_task_secrets         { my ( $self, $value ) = @_; return $self->{task_secrets} = $value; }
  sub get_required_resources   { return shift->{required_resources}; }
  sub fetch_secrets            { return Local::Secrets->new; }
  sub fetch_iam                { return $main::aws{iam}; }
  sub resolve_image_name       { return $_[1]; }
  sub write_taskdef            { my ( $self, $name, $taskdef ) = @_; return $self->{taskdefs}->{$name} = $taskdef; }
  sub save_policy              { return; }
  sub display_diffs            { return; }
  sub add_volumes              { return; }
  sub update_config            { return; }
  sub validate_teardown        { return; }
  sub _delete_task_definitions { push @main::calls, 'delete definitions'; return; }
  sub _delete_service          { push @main::calls, 'delete service';     return; }
  sub _delete_scheduled_task   { push @main::calls, 'delete schedule';    return; }
  sub _delete_target_group     { return; }
  sub log_info                 { return; }
  sub log_debug                { return; }
  sub log_trace                { return; }
  sub log_warn                 { my ( $self, $format, @args ) = @_; push @main::log, sprintf $format, @args; return; }
}

########################################################################
sub config {
########################################################################
  my (%policies) = @_;

  my $config = {
    app       => { name => 'my-app' },
    region    => 'us-east-1',
    log_group => { name => '/ecs/my-app', arn => 'arn:logs' },
    cluster   => { name => 'my-app-cluster' },
    bucket    => { name => 'reports' },
    queue     => { name => 'orders', arn => 'arn:queue' },
    tasks     => {
      backend => { type => 'daemon', image => 'backend', secrets => ['/backend/key:BACKEND'] },
      job     => { type => 'task',   image => 'job',     secrets => ['/job/key:JOB'], schedule => 'daily at 02:00' },
      web     => { type => 'daemon', image => 'web',     secrets => ['/web/key:WEB'] },
    },
  };

  foreach my $name ( keys %policies ) {
    $config->{tasks}->{$name}->{policies} = $policies{$name};
  }

  return $config;
}

########################################################################
sub build {
########################################################################
  my ( $config, $dryrun ) = @_;

  @calls = @log = ();

  my $stack = Local::Stack->new( config => $config, dryrun => $dryrun ? '(dryrun)' : q{} );
  $stack->check_task_policies;
  $stack->create_taskdef_files;
  $stack->build_iam_role;

  return $stack;
}

########################################################################
sub statements {
########################################################################
  my ( $role, $policy ) = @_;

  my %found;

  foreach my $statement ( @{ ( $aws{roles}->{$role}->{inline}->{$policy} // {} )->{Statement} // [] } ) {
    my $resource = $statement->{Resource};
    $found{$_} = 1 foreach ref $resource ? @{$resource} : $resource;
  }

  return [ sort keys %found ];
}

my $SHARED = 'FargateMyAppTaskRole';
my $ROLE   = 'FargateMyApp-backend-TaskRole';
my $POLICY = 'FargateMyApp-backend-TaskPolicy';

subtest 'without policies' => sub {
  %aws = ( iam => Local::IAM->new );
  my $stack = build( config() );

  is_deeply [ sort keys %{ $aws{roles} } ], [ 'FargateMyAppRole', $SHARED ], 'shared roles only';
  like $stack->{taskdefs}->{backend}->{taskRoleArn}, qr/\/$SHARED\z/xsm, 'task definition';
  is_deeply [ grep {/secret/xsm} @{ statements( $SHARED, 'FargateMyAppTaskPolicy' ) } ],
    [qw(arn:secret:/backend/key arn:secret:/job/key arn:secret:/web/key)], 'all secrets, as before';
};

subtest 'role of a task' => sub {
  my $config = config( backend => [ 'queue', 'secrets', $DATA ] );
  %aws = ( iam => Local::IAM->new );

  my $stack = build( $config, 1 );
  is_deeply \@calls, [], 'plan changes nothing';
  like "@log", qr/role:\s\[$ROLE\]\swill\sbe\screated/xsm,      'shows the role';
  like "@log", qr/policy:\s\[$POLICY\]\swill\sbe\screated/xsm,  'the policy';
  like "@log", qr/CustomerDataAccess\]\swill\sbe\sattached/xsm, 'and the managed policy';

  $stack = build($config);
  like $stack->{taskdefs}->{backend}->{taskRoleArn}, qr/\/$ROLE\z/xsm,   'role of its own';
  like $stack->{taskdefs}->{web}->{taskRoleArn},     qr/\/$SHARED\z/xsm, 'the others have the shared one';
  is $config->{tasks}->{backend}->{task_role}->{arn}, "arn:aws:iam::$ACCOUNT:role/$ROLE", 'saved';

  is_deeply statements( $ROLE, $POLICY ),     [qw(arn:queue arn:secret:/backend/key)], 'queue and its own secrets, no bucket';
  is_deeply $aws{roles}->{$ROLE}->{attached}, [$DATA],                                 'managed policy';

  is_deeply [ grep {/secret/xsm} @{ statements( $SHARED, 'FargateMyAppTaskPolicy' ) } ],
    [qw(arn:secret:/job/key arn:secret:/web/key)], 'the shared role does not have its secrets';
  is_deeply [ grep {/secret/xsm} @{ statements( 'FargateMyAppRole', 'FargateMyAppPolicy' ) } ],
    [qw(arn:secret:/backend/key arn:secret:/job/key arn:secret:/web/key)], 'the execution role has all of them';

  $stack = build( $config, 1 );
  is App::FargateStack::Builder::count_resources( $stack->{required_resources} ), 0, 'no change the next time';

  $config->{tasks}->{backend}->{policies} = ['bucket'];
  build($config);
  is_deeply statements( $ROLE, $POLICY ),     [qw(arn:aws:s3:::reports arn:aws:s3:::reports/*)], 'another list';
  is_deeply $aws{roles}->{$ROLE}->{attached}, [],                                                'detached';

  $config->{tasks}->{backend}->{policies} = [];
  build($config);
  is_deeply $aws{roles}->{$ROLE}, { inline => {}, attached => [] }, 'no permissions';
  like $stack->{taskdefs}->{backend}->{taskRoleArn}, qr/\/$ROLE\z/xsm, 'still its own role';
};

subtest 'scheduled task' => sub {
  my $config = config( job => ['bucket'], backend => [] );
  $config->{role}      = { arn => 'arn:execution' };
  $config->{task_role} = { arn => 'arn:shared' };

  my $pass_role = sub {
    my ($statement) = grep { $_->{Action} eq 'iam:PassRole' } Local::Stack->new( config => $config )->add_events_policy;
    return $statement->{Resource};
  };

  my $arn = "arn:aws:iam::$ACCOUNT:role/FargateMyApp-job-TaskRole";
  is_deeply $pass_role->(), [ 'arn:execution', 'arn:shared', $arn ], 'may pass its role, before it exists';

  $config->{tasks}->{job}->{task_role} = { name => 'other', arn => 'arn:other' };
  is_deeply $pass_role->(), [ 'arn:execution', 'arn:shared', 'arn:other' ], 'and after';

  $config->{tasks}->{web} = { type => 'task', schedule => 'daily at 03:00', policies => [], task_role => { arn => 'arn:web' } };
  is_deeply $pass_role->(), [ 'arn:execution', 'arn:shared', 'arn:other', 'arn:web' ], 'of all scheduled tasks';
};

subtest 'teardown' => sub {
  my $config = config( backend => [ 'queue', $DATA ], job => ['secrets'] );
  %aws = ( iam => Local::IAM->new );
  build($config);

  local $App::FargateStack::Builder::TEARDOWN_REPORT = {};
  @calls = ();
  Local::Stack->new( config => $config, dryrun => '(dryrun)' )->_delete_workload('backend');
  ok $aws{roles}->{$ROLE},                     'dryrun';
  ok $config->{tasks}->{backend}->{task_role}, 'still known';

  @calls = ();
  Local::Stack->new( config => $config, dryrun => q{} )->_delete_workload('backend');
  is_deeply \@calls, [ 'delete service', 'delete definitions', "delete $ROLE" ], 'the role is deleted last';
  ok !$aws{roles}->{$ROLE},                            'gone';
  ok $aws{roles}->{'FargateMyApp-job-TaskRole'},       'the role of another task is not deleted';
  ok !exists $config->{tasks}->{backend}->{task_role}, 'forgotten';
  ok $config->{tasks}->{backend}->{policies},          'policies are still configured';

  @calls = ();
  Local::Stack->new( config => $config, dryrun => q{} )->_delete_workload('web');
  is_deeply \@calls, [ 'delete service', 'delete definitions' ], 'a task without a role';
};

subtest 'not valid' => sub {
  my $check = sub {
    my ( $config, %args ) = @_;
    return eval { Local::Stack->new( config => $config )->check_task_policies; };
  };

  %aws = ( iam => Local::IAM->new );

  ok $check->( config() ),                                                                'without policies';
  ok $check->( config( web => [], backend => [ 'bucket', 'queue', 'secrets', $DATA ] ) ), 'valid';

  foreach my $test (
    [ 'not a list', 'queue',    qr/task\s\[web\]\smust\sbe\sa\slist/xsm ],
    [ 'misspelled', ['queues'], qr/\[queues\]\sin\spolicies\sof\stask\s\[web\]\sis\snot\svalid/xsm ],
    [ 'missing policy', ["arn:aws:iam::$ACCOUNT:policy/missing"],
      qr/missing\]\sin\spolicies\sof\stask\s\[web\]\sdoes\snot\sexist/xsm
    ],
  ) {
    my ( $name, $policies, $error ) = @{$test};
    ok !$check->( config( web => $policies ) ), $name;
    like $EVAL_ERROR, $error, 'says why';
  }

  foreach my $section (qw(bucket queue)) {
    my $config = config( web => [$section] );
    delete $config->{$section};
    ok !$check->($config), "no $section";
    like $EVAL_ERROR, qr/has\s\[$section\],\sbut\sthe\sstack\shas\sno\s$section/xsm, 'says why';
  }

  my $config = config( web => ['secrets'] );
  delete $config->{tasks}->{web}->{secrets};
  ok !$check->($config), 'no secrets';
  like $EVAL_ERROR, qr/the\stask\shas\sno\ssecrets/xsm, 'says why';

  my $long = 'a' x 50;
  $config = config();
  $config->{tasks}->{$long} = { type => 'task', policies => [] };
  ok !$check->($config), 'long name';
  like $EVAL_ERROR, qr/more\sthan\s64\scharacters/xsm, 'says why';
  $config->{tasks}->{$long}->{task_role}->{name} = 'short';
  ok $check->($config), 'with another name';

  $config->{tasks}->{web}->{policies} = [];
  $config->{tasks}->{web}->{task_role}->{name} = 'SHORT';
  ok !$check->($config), 'same role';
  like $EVAL_ERROR, qr/have\sthe\ssame\srole\sname/xsm, 'says why';
};

done_testing;
