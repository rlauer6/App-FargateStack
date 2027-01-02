#!/usr/bin/env perl

# The probe for the network smoke test may only change its own group

use strict;
use warnings;

use App::EC2;
use App::ECS;
use English qw(-no_match_vars);
use File::Temp qw(tempdir);
use Test::More;
use YAML qw(DumpFile);

my $probe = './smoke-tests/network-probe';

plan skip_all => 'smoke tests are not in the distribution'
  if !-f $probe;

our ( %aws, @calls );

{

  package Local::AWS;

  sub describe_security_group { return $main::aws{group}; }
  sub create_security_group   { my ( $self, @args ) = @_; push @main::calls, "create $args[0]"; return 'sg-test'; }
  sub vpc_cidr_blocks         { return qw(10.0.0.0/16 10.1.0.0/16); }
  sub delete_security_group   { my ( $self, $id ) = @_; push @main::calls, "delete $id"; return; }

  sub describe_services {
    return [ { networkConfiguration => { awsvpcConfiguration => { securityGroups => $main::aws{service} } } } ];
  }

  sub check_result {
    my ( $self, %args ) = ( shift, @_ % 2 ? @_[ 0 .. $#_ - 1 ] : @_ );
    return $args{regexp} && $main::aws{in_use}-- > 0 ? 0 : 1;
  }

  sub authorize_security_group_ingress {
    my ( $self, %args ) = @_;

    return push @main::calls, "open $args{port} $args{cidr} in $args{group_id}";
  }

  sub describe_security_group_rules { my ( $self, %args ) = @_; return $main::aws{rules}->{ $args{group_id} }; }

  sub revoke_security_group_rules { my ( $self, @args ) = @_; return push @main::calls, "revoke @args"; }
}

{
  no warnings qw(once redefine); ## no critic
  *App::EC2::new = sub { return bless {}, 'Local::AWS' };
  *App::ECS::new = sub { return bless {}, 'Local::AWS' };
}

require $probe;

{
  no warnings 'once'; ## no critic
  $main::DELETE_INTERVAL = 0;
  $main::DELETE_ATTEMPTS = 3;
}

my $file = tempdir( CLEANUP => 1 ) . '/config.yml';

########################################################################
sub probe {
########################################################################
  my ( $action, %args ) = @_;

  @calls = ();
  %aws   = (
    group   => { GroupId => 'sg-test', Description => 'App::FargateStack network smoke test' },
    service => ['sg-task'],
    in_use  => 0,
    %args
  );

  DumpFile(
    $file,
    { app             => { name => $args{name} // 'lps-smoke-network' },
      vpc_id          => 'vpc-1',
      cluster         => { name    => 'demo' },
      security_groups => { fargate => { group_id => 'sg-task' } },
    }
  );

  my $output = q{};
  open my $fh, '>', \$output or die $OS_ERROR;
  my $stdout = select $fh;
  my $result = eval { main( $file, $action ); };
  my $error  = $EVAL_ERROR;
  select $stdout;
  close $fh or die $OS_ERROR;

  return $error || $output;
}

my @OPEN
  = map { { FromPort => 8080, CidrIpv4 => $_, Description => 'allow_ports of lps-smoke-network' } } qw(10.0.0.0/16 10.1.0.0/16);

subtest 'group' => sub {
  like probe( 'create', group => undef ), qr/created:\s\[sg-test\]/xsm, 'create';
  is_deeply \@calls, ['create lps-smoke-network-test'], 'without rules';

  probe('allow');
  is_deeply \@calls, [ 'open 80 10.0.0.0/16 in sg-test', 'open 80 10.1.0.0/16 in sg-test' ], 'for the VPC only';

  probe(
    'deny',
    rules => {
      'sg-test' =>
        [ { SecurityGroupRuleId => 'r1' }, { SecurityGroupRuleId => 'r2' }, { SecurityGroupRuleId => 'r3', IsEgress => 1 } ]
    }
  );
  is_deeply \@calls, ['revoke sg-test r1 r2'], 'only ingress rules';

  like probe( 'delete', in_use => 2 ), qr/still\sin\suse.*deleted/xsm, 'delete waits';
  is scalar(@calls), 3, 'and tries again';
  like probe( 'delete', in_use => 9 ), qr/Could\snot\sdelete/xsm, 'not forever';
};

subtest 'service' => sub {
  my %attached = ( service => [qw(sg-test sg-task)], rules => { 'sg-task' => \@OPEN } );

  like probe( 'attached', %attached ), qr/has\sthe\ssecurity\sgroups/xsm, 'attached';
  like probe('detached'),              qr/has\sthe\ssecurity\sgroups/xsm, 'detached';

  like probe( 'attached', %attached, service => ['sg-task'] ), qr/\[sg-task\]\sand\snot\s\[sg-task,sg-test\]/xsm,
    'group missing';
  like probe( 'attached', %attached, rules => {} ), qr/allow_ports\shas\sopened\s\[\]/xsm, 'port not open';
  like probe( 'detached', rules => { 'sg-task' => \@OPEN } ), qr/and\snot\s\[\]/xsm, 'port still open';
};

subtest 'refuses' => sub {
  foreach my $action (qw(allow deny delete)) {
    like probe( $action, group => { GroupId => 'sg-other', Description => 'other' } ), qr/not\screated\sby\sthis\stest/xsm,
      "$action of another group";
    is scalar(@calls), 0, 'nothing changed';
  }

  like probe('create'),                        qr/left\sfrom\san\searlier\srun/xsm,        'group exists';
  like probe( 'allow', name => 'production' ), qr/Expected\sthe\snetwork\ssmoke\stest/xsm, 'another stack';
  like probe('other'),                         qr/usage/xsm,                               'unknown action';
  is scalar(@calls), 0, 'nothing changed';
};

done_testing;
