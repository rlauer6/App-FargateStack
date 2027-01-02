#!/usr/bin/env perl

# The probe for the role smoke test may only change its own secret

use strict;
use warnings;

use App::ECS;
use App::IAM;
use App::SecretsManager;
use English qw(-no_match_vars);
use File::Temp qw(tempdir);
use Test::More;
use YAML qw(DumpFile);

my $probe = './smoke-tests/role-probe';

plan skip_all => 'smoke tests are not in the distribution'
  if !-f $probe;

our ( %aws, @calls );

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
    die "$error\n";
  }

  # Secrets Manager
  sub find_secret_arn { return $main::aws{unlisted}-- > 0 ? undef : 'arn:secret'; }

  sub _request {
    my ( $self, $operation, $args ) = @_;

    return $self->$operation($args);
  }

  sub DescribeSecret {
    my ($self) = @_;

    if ( $main::aws{secret} && $main::aws{secret}->{DeletedDate} && $main::aws{deleting}-- <= 0 ) {
      delete $main::aws{secret};
    }

    return $main::aws{secret} // $self->fail('ResourceNotFoundException');
  }

  sub CreateSecret {
    my ( $self, $args ) = @_;

    push @main::calls, "create $args->{Name}";
    $main::aws{created} = $args;
    return $main::aws{secret} = { ARN => 'arn:secret', Description => $args->{Description} };
  }

  sub DeleteSecret {
    my ( $self, $args ) = @_;

    return push @main::calls, 'delete ' . $args->{SecretId} . ( $args->{ForceDeleteWithoutRecovery} ? ' at once' : q{} );
  }

  # ECS
  sub describe_services {
    my $deployments = @{ $main::aws{service} } > 1 ? shift @{ $main::aws{service} } : $main::aws{service}->[0];
    return [ { deployments => [ map { { taskDefinition => $_ } } @{$deployments} ] } ];
  }

  sub describe_task_definition { my ( $self, $name ) = @_; return { taskRoleArn => "arn:aws:iam::1:role/$name" }; }

  # IAM
  sub role_exists {
    my ( $self, $name ) = @_;
    return $main::aws{can}->{$name} ? { Arn => $name } : $self->fail('NoSuchEntity');
  }

  sub SimulatePrincipalPolicy {
    my ( $self, $args ) = @_;

    push @main::calls, "simulate @{$args->{ActionNames}} @{$args->{ResourceArns}}";

    my $decisions = $main::aws{can}->{ $args->{PolicySourceArn} };
    return [ { EvalDecision => @{$decisions} > 1 ? shift @{$decisions} : $decisions->[0] } ];
  }

  sub attached_policies { return @{ $main::aws{attached} // [] }; }
}

{
  no warnings qw(once redefine); ## no critic
  *App::ECS::new            = sub { return bless {}, 'Local::AWS' };
  *App::IAM::new            = sub { return bless {}, 'Local::AWS' };
  *App::SecretsManager::new = sub { return bless {}, 'Local::AWS' };
}

require $probe;

{
  no warnings 'once'; ## no critic
  $main::INTERVAL = 0;
  $main::ATTEMPTS = 3;
}

my $SHARED  = 'FargateLpsSmokeRoleTaskRole';
my $OWN     = 'FargateLpsSmokeRole-lps-smoke-role-TaskRole';
my $SECRET  = '/lps-smoke-role/password';
my $MANAGED = 'arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess';
my %OURS    = ( ARN => 'arn:secret', Description => 'App::FargateStack role smoke test' );

my $file = tempdir( CLEANUP => 1 ) . '/config.yml';

########################################################################
sub probe {
########################################################################
  my ( $action, %args ) = @_;

  @calls = ();
  %aws   = ( secret => {%OURS}, unlisted => 0, %args );

  DumpFile( $file, { app => { name => $args{name} // 'lps-smoke-role' }, cluster => { name => 'demo' } } );

  my $output = q{};
  open my $fh, '>', \$output or die $OS_ERROR;
  my $stdout = select $fh;
  my $result = eval { main( $file, $action ); };
  my $error  = $EVAL_ERROR;
  select $stdout;
  close $fh or die $OS_ERROR;

  return $output . $error;
}

########################################################################
# The roles of the service, and if each of the two can read the secret
########################################################################
sub state_of {
########################################################################
  my ( $service, $shared, $own ) = @_;

  my ( $yes, $no ) = qw(allowed implicitDeny);

  return (
    service => [$service],
    can     => { $SHARED => [ $shared ? $yes : $no ], $own // 0 ? ( $OWN => [$yes] ) : ( $OWN => [$no] ) }
  );
}

# the names that App::FargateStack will use
subtest 'names' => sub {
  use_ok('App::FargateStack::Builder::Utils');
  use_ok('App::FargateStack::Constants');

  {

    package Local::Stack;
    sub get_config     { return { app => { name => 'lps-smoke-role' } }; }
    sub normalize_name { goto &App::FargateStack::Builder::Utils::normalize_name; }
  }

  my $name = $App::FargateStack::Constants::DEFAULT_NAMES{'role-name'};
  is $name->( bless( {}, 'Local::Stack' ), 'task' ), $SHARED, 'shared role';
  is $name->( bless( {}, 'Local::Stack' ), 'task', 'lps-smoke-role' ), $OWN, 'role of the task';
};

subtest 'secret' => sub {
  like probe( 'create', secret => undef, unlisted => 2 ), qr/Waiting:\sthe\ssecret\sis\slisted.*is\sready/xsm, 'create waits';
  is_deeply \@calls, ["create $SECRET"], 'created once';
  like $aws{created}->{ClientRequestToken}, qr/\A[[:xdigit:]]{32}\z/xsm, 'with a token';

  like probe( 'create', secret => undef, unlisted => 9 ), qr/Failed:\sthe\ssecret\sis\slisted/xsm, 'not forever';

  like probe('create'), qr/is\sready/xsm, 'of an earlier run';
  is scalar(@calls), 0, 'used again';

  like probe( 'create', secret => { %OURS, DeletedDate => 1 }, deleting => 2 ), qr/is\sdeleted.*is\sready/xsm, 'being deleted';
  is_deeply \@calls, ["create $SECRET"], 'created after that';

  like probe('delete'), qr/deleted/xsm, 'delete';
  is_deeply \@calls, ["delete $SECRET at once"], 'the name can be used again';
};

subtest 'roles' => sub {
  my %states = (
    shared  => [ state_of( [$SHARED], 1 ) ],
    both    => [ state_of( [$SHARED], 1, 1 ) ],
    updated => [ state_of( [$OWN],    1, 1 ) ],
    own     => [ state_of( [$OWN],    0, 1 ) ],
    managed => [ state_of( [$OWN],    0, 0 ), attached => [$MANAGED] ],
  );

  foreach my $state ( sort keys %states ) {
    unlike probe( $state, @{ $states{$state} } ), qr/Failed|Waiting|not\sfound/xsm, $state;
  }

  is_deeply [ sort { $a cmp $b } keys %{ { map { $_ => 1 } @calls } } ],
    ['simulate secretsmanager:GetSecretValue arn:secret'], 'what IAM is asked';

  like probe( 'both',    state_of( [$SHARED], 0, 1 ) ), qr/Failed:\s\[$SHARED\]\scan\sread/xsm,    'the bug of 1.1.4-5';
  like probe( 'own',     state_of( [$OWN],    1, 1 ) ), qr/Failed:\s\[$SHARED\]\scannot\sread/xsm, 'shared role keeps it';
  like probe( 'both',    state_of( [$OWN],    1, 1 ) ), qr/Failed:\sthe\sservice/xsm,              'another role';
  like probe( 'managed', state_of( [$OWN],    0, 0 ) ), qr/has\sthe\spolicies\s\[\]/xsm,           'policy not attached';

  my $output = probe( 'updated', state_of( [$OWN], 1, 1 ), service => [ [ $OWN, $SHARED ], [$OWN] ] );
  like $output,   qr/Waiting:\sthe\sservice\shas\sthe\srole\s\[$OWN\],\sfound\s\[$OWN,$SHARED\]/xsm, 'waits for the deployment';
  unlike $output, qr/Failed/xsm,                                                                     'until it is done';

  $output = probe( 'own', service => [ [$OWN] ], can => { $SHARED => [qw(allowed implicitDeny)], $OWN => ['allowed'] } );
  like $output,   qr/Waiting:\s\[$SHARED\]\scannot/xsm, 'waits for a changed policy';
  unlike $output, qr/Failed/xsm,                        'until it takes effect';
};

subtest 'after destroy' => sub {
  like probe('gone'), qr/still\sexists/xsm, 'no roles';
  like probe( 'gone', can    => { $OWN => ['allowed'] } ), qr/Failed:\s\[$OWN\]\sis\sdeleted/xsm, 'role is left';
  like probe( 'gone', secret => undef ),                   qr/must\snot\sdelete/xsm,              'secret is gone';
};

subtest 'refuses' => sub {
  foreach my $action (qw(create delete)) {
    like probe( $action, secret => { Description => 'other' } ), qr/not\screated\sby\sthis\stest/xsm,
      "$action of another secret";
    is scalar(@calls), 0, 'nothing changed';
  }

  like probe( 'create', name => 'production' ), qr/Expected\sthe\srole\ssmoke\stest/xsm, 'another stack';
  like probe('other'),                          qr/usage/xsm,                            'unknown action';
  is scalar(@calls), 0, 'nothing changed';
};

done_testing;
