#!/usr/bin/env perl

# Managed policies of a role. We may only detach what we have attached.

use strict;
use warnings;

use App::FargateStack;
use App::FargateStack::Builder;
use App::FargateStack::Builder::IAM;
use App::IAM;
use English qw(-no_match_vars);
use Test::More;

our ( %aws, @calls, @log );

my $ACCOUNT = '123456789012';

########################################################################
sub arn { return sprintf 'arn:aws:iam::%s:policy/%s', $ACCOUNT, shift; }
########################################################################

{

  package Local::IAM;

  sub new { return bless {}, shift; }

  sub check_result {
    my ( $self, @args ) = @_;

    pop @args
      if @args % 2;
    my %args = @args;

    my $error = delete $self->{error};

    return 1
      if !$error;
    return 0
      if $args{regexp} && $error =~ $args{regexp};

    die sprintf "%s\n%s\n", $args{message}, $error;
  }

  sub get_policy {
    my ( $self, $arn ) = @_;

    return { Arn => $arn }
      if $main::aws{policies}->{$arn};

    $self->{error} = $main::aws{denied} ? 'AccessDenied' : 'NoSuchEntity';
    return;
  }

  sub attached_policies {
    my ( $self, $role ) = @_;

    return @{ $main::aws{attached} }
      if $main::aws{attached};

    $self->{error} = 'NoSuchEntity';
    return;
  }

  sub attach_role_policy {
    my ( $self, $role, $arn ) = @_;

    push @main::calls, "attach $arn";

    if ( $main::aws{fail} ) {
      $self->{error} = 'LimitExceeded';
      return;
    }

    push @{ $main::aws{attached} }, $arn;
    return {};
  }

  sub detach_role_policy {
    my ( $self, $role, $arn ) = @_;

    push @main::calls, "detach $arn";
    $main::aws{attached} = [ grep { $_ ne $arn } @{ $main::aws{attached} } ];
    return {};
  }

  sub delete_role_policy { push @main::calls, 'delete inline'; return {}; }

  sub delete_role {
    my ($self) = @_;

    push @main::calls, 'delete role';
    $self->{error} = 'DeleteConflict'
      if @{ $main::aws{attached} // [] };

    return {};
  }

  package Local::Stack;

  use parent -norequire, qw(App::FargateStack);

  sub new                    { my ( $class, %options ) = @_; return bless {%options}, $class; }
  sub get                    { my ( $self, $name ) = @_; return $self->{$name}; }
  sub set                    { my ( $self, $name, $value ) = @_; return $self->{$name} = $value; }
  sub get_config             { return shift->{config}; }
  sub get_dryrun             { return shift->{dryrun}; }
  sub get_cache              { return q{}; }
  sub set__var_pool          { return; }
  sub get_account            { return $ACCOUNT; }
  sub get_required_resources { return shift->{required_resources}; }
  sub create_default         { return 'default'; }
  sub log_info               { return; }
  sub log_warn               { my ( $self, $format, @args ) = @_; push @main::log, sprintf $format, @args; return; }
}

my $iam = Local::IAM->new;
{
  no warnings 'once'; ## no critic
  *Local::Stack::fetch_iam = sub { return $iam; };
}

########################################################################
sub attach {
########################################################################
  my ( $role, $dryrun, @policies ) = @_;

  @calls = @log = ();

  my $stack = Local::Stack->new( dryrun => $dryrun ? '(dryrun)' : q{}, config => {} );
  $stack->attach_managed_policies( $role, map { arn($_) } @policies );

  return App::FargateStack::Builder::count_resources( $stack->{required_resources} );
}

subtest 'attach and detach' => sub {
  my $role = { name => 'ecs-role' };
  %aws = ( attached => undef );

  is attach($role), 0, 'not configured';

  is attach( $role, 1, 'one', 'two', 'one' ), 2, 'plan with a role that does not exist';
  is_deeply \@calls, [], 'changes nothing';
  is $role->{attached_policies}, undef, 'not recorded';
  like $log[0], qr/one\]\swill\sbe\sattached\sto\srole\s\[ecs-role\].*[(]dryrun[)]\z/xsm, 'message';

  $aws{attached} = [ arn('theirs') ];
  is attach( $role, 0, 'two', 'one' ), 2, 'apply';
  is_deeply \@calls, [ 'attach ' . arn('two'), 'attach ' . arn('one') ], 'attached';
  is_deeply $role->{attached_policies}, [ arn('one'), arn('two') ], 'recorded';

  is attach( $role, 0, 'one', 'two' ), 0, 'no change the next time';
  is_deeply \@calls, [], 'nothing done';

  is attach( $role, 1, 'two', 'theirs' ), 1, 'plan shows what is removed';
  like "@log", qr/one\]\swill\sbe\sdetached/xsm, 'message';

  attach( $role, 0, 'two', 'theirs' );
  is_deeply \@calls,                    [ 'detach ' . arn('one') ], 'detached';
  is_deeply $role->{attached_policies}, [ arn('two') ],             'theirs is not ours';

  attach($role);
  is_deeply \@calls,        [ 'detach ' . arn('two') ], 'all removed from the configuration';
  is_deeply $aws{attached}, [ arn('theirs') ],          'theirs is still attached';
  ok !exists $role->{attached_policies}, 'nothing recorded';
};

subtest 'attached or detached by others' => sub {
  my $role = { name => 'ecs-role', attached_policies => [ arn('one'), arn('two') ] };
  %aws = ( attached => [ arn('one') ] );

  is attach( $role, 0, 'one', 'two' ), 1, 'attached again';
  is_deeply \@calls, [ 'attach ' . arn('two') ], 'only the missing one';

  $aws{attached} = [];
  is attach($role), 0, 'already detached';
  ok !exists $role->{attached_policies}, 'forgotten';
};

subtest 'errors' => sub {
  my $role = { name => 'ecs-role' };
  %aws = ( attached => [], fail => 1 );
  ok !eval { attach( $role, 0, 'one' ); return 1; }, 'could not attach';
  is_deeply $role->{attached_policies}, [ arn('one') ], 'recorded, so that it is detached by destroy';

  %aws = ( attached => [ map { arn("p$_") } 1 .. 19 ] );
  attach( { name => 'ecs-role' }, 1, 'one' );
  unlike "@log", qr/AWS\sallows/xsm, 'up to the default';
  attach( { name => 'ecs-role' }, 1, 'one', 'two' );
  like "@log", qr/21\smanaged\spolicies,\sAWS\sallows\s20/xsm, 'more than the default';
  ok !eval { attach( { name => 'ecs-role' }, 1, 1 .. 7 ); return 1; }, 'more than AWS allows at all';
  like $EVAL_ERROR, qr/26\smanaged\spolicies,\sAWS\sallows\s25/xsm, 'says so';
};

subtest 'valid' => sub {
  my $check = sub {
    my ($policies) = @_;
    return Local::Stack->new( config => { execution_policies => $policies } )->check_execution_policies;
  };

  %aws = ( policies => { arn('one') => 1, arn('path/two') => 1, 'arn:aws:iam::aws:policy/ReadOnlyAccess' => 1 } );

  ok( Local::Stack->new( config => {} )->check_execution_policies, 'not configured' );
  ok $check->( [] ),                                                                        'empty';
  ok $check->( [ arn('one'), arn('path/two'), 'arn:aws:iam::aws:policy/ReadOnlyAccess' ] ), 'ours and those of AWS';

  foreach my $test (
    [ 'not a list',      arn('one'),                               qr/execution_policies\smust\sbe\sa\slist/xsm ],
    [ 'name',            ['ReadOnlyAccess'],                       qr/is\snot\sthe\sARN/xsm ],
    [ 'empty entry',     [undef],                                  qr/is\snot\sthe\sARN/xsm ],
    [ 'role',            ["arn:aws:iam::$ACCOUNT:role/one"],       qr/is\snot\sthe\sARN/xsm ],
    [ 'another account', ['arn:aws:iam::210987654321:policy/one'], qr/is\sin\sanother\saccount/xsm ],
    [ 'does not exist',  [ arn('one'), arn('three') ],             qr/three\]\sin\sexecution_policies\sdoes\snot\sexist/xsm ],
  ) {
    my ( $name, $policies, $error ) = @{$test};
    ok !eval { $check->($policies); return 1; }, $name;
    like $EVAL_ERROR, $error, 'says why';
  }

  $aws{denied} = 1;
  ok !eval { $check->( [ arn('three') ] ); return 1; }, 'not allowed to look';
  like $EVAL_ERROR, qr/AccessDenied/xsm, 'error of AWS';
};

subtest 'destroy' => sub {
  my $config = {
    role => { name => 'ecs-role', arn => 'arn:role', policy_name => 'inline', attached_policies => [ arn('one'), arn('two') ] },
    task_role => {},
  };

  foreach my $dryrun ( '(dryrun)', q{} ) {
    @calls = ();
    %aws   = ( attached => [ arn('one'), arn('two') ] );

    local $App::FargateStack::Builder::TEARDOWN_REPORT = {};
    Local::Stack->new( dryrun => $dryrun, config => $config )->_delete_roles;

    is_deeply \@calls, $dryrun ? [] : [ 'delete inline', 'detach ' . arn('one'), 'detach ' . arn('two'), 'delete role' ],
      $dryrun ? 'dryrun' : 'detached before the role is deleted';
    is scalar keys %{ $App::FargateStack::Builder::TEARDOWN_REPORT->{'IAM policy attachment'} }, 2, 'in the report';
  }

  is_deeply $config->{role}, {}, 'forgotten';
};

subtest 'client' => sub {
  my @requests;
  no warnings 'redefine'; ## no critic
  local *App::IAM::_request
    = sub { my ( $self, @args ) = @_; push @requests, [@args]; return [ { PolicyArn => arn('one') } ]; };

  my $client = bless {}, 'App::IAM';
  $client->get_policy('arn');
  is_deeply [ $client->attached_policies('role') ], [ arn('one') ], 'ARNs';
  $client->attach_role_policy( 'role', 'arn' );
  $client->detach_role_policy( 'role', 'arn' );

  is_deeply \@requests,
    [
    [ GetPolicy                => { PolicyArn => 'arn' },  'Policy' ],
    [ ListAttachedRolePolicies => { RoleName  => 'role' }, 'AttachedPolicies' ],
    [ AttachRolePolicy         => { RoleName  => 'role', PolicyArn => 'arn' } ],
    [ DetachRolePolicy         => { RoleName  => 'role', PolicyArn => 'arn' } ],
    ],
    'requests';
};

done_testing;
