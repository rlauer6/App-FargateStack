#!/usr/bin/env perl

use strict;
use warnings;

use App::FargateStack::Checker;
use English qw(-no_match_vars);
use Test::More;

{
  package Local::Checker;

  sub new {
    my ($class) = @_;

    return bless {
      profile => 'sandbox',
      region => 'us-east-1',
      dns => 1,
      https => 1,
      check_secrets => 1,
      args => [],
      calls => [],
      subnets => [
        { VpcId => 'vpc-one', AvailabilityZone => 'us-east-1a' },
        { VpcId => 'vpc-one', AvailabilityZone => 'us-east-1b' },
      ],
      vpcs => [{ VpcId => 'vpc-one' }, { VpcId => 'vpc-two' }],
      nat => [{ VpcId => 'vpc-one', State => 'available' }],
      endpoints => [],
      decisions => [ 'allowed' ],
    }, $class;
  }

  sub get_profile { return shift->{profile}; }
  sub get_region { return shift->{region}; }
  sub get_route53_profile { return shift->{dns_profile}; }
  sub get_no_profile { return shift->{no_profile}; }
  sub get_log_level { return 'info'; }
  sub get_logger { return shift; }
  sub info { return; }
  sub get_dns { return shift->{dns}; }
  sub get_https { return shift->{https}; }
  sub get_check_secrets { return shift->{check_secrets}; }
  sub get_account { return shift->{account}; }
  sub set_account { $_[0]->{account} = $_[1]; return; }
  sub get_args { return @{ shift->{args} }; }
  sub fetch_api {
    my ( $self, $service, %options ) = @_;

    push @{ $self->{calls} }, [ $service, { %options, logger => undef } ];

    return $self;
  }

  sub get_caller_identity {
    my ($self) = @_;

    return
      if $self->{no_identity};

    return { Account => '123456789012', Arn => 'arn:aws:iam::123456789012:user/deployer' };
  }

  sub role_exists { return {}; }
  sub describe_vpcs { return shift->{vpcs}; }
  sub describe_subnets { return shift->{subnets}; }
  sub describe_nat_gateways { return shift->{nat}; }
  sub describe_vpc_endpoints { return shift->{endpoints}; }
  sub describe_internet_gateways { return shift->{gateways}; }
  sub list_clusters { return []; }
  sub list_task_definitions { return []; }
  sub describe_load_balancers { return []; }
  sub describe_log_groups { return shift->{logs_denied} ? undef : []; }
  sub describe_repositories { return []; }
  sub list_event_buses { return []; }
  sub list_hosted_zones { return []; }
  sub list_certificates { return []; }

  sub simulate_passrole {
    my ( $self, @args ) = @_;

    push @{ $self->{simulations} }, \@args;

    return $self->{decisions};
  }
}

subtest 'check command with no target roles' => sub {
  my $app = Local::Checker->new;
  $app->{dns_profile} = 'dns';

  my @tables;
  {
    no warnings 'redefine';
    local *App::FargateStack::Checker::easy_table = sub {
      my %args = @_;

      push @tables, $args{data};

      return q{};
    };

    is App::FargateStack::Checker::check_fargate_env($app), 1, 'warning when PassRole not assessed';
  }

  my %rows = map { $_->{Check} => $_ } @{ $tables[0] };
  is $rows{'Credentials'}->{Status}, 'PASS', 'credentials visible';
  is $rows{'Egress'}->{Status}, 'PASS', 'NAT in candidate VPC';
  is $rows{'Secrets Manager'}->{Status}, 'PASS', 'NAT accepted for secrets';
  is $rows{'iam:PassRole'}->{Status}, 'WARN', 'no invented role names';
  ok !exists $app->{simulations}, 'no simulation requested';

  my ($dns) = grep { $_->[0] eq 'Route53' } @{ $app->{calls} };
  is $dns->[1]->{profile}, 'dns', 'Route53 profile honored';

  my ($ec2) = grep { $_->[0] eq 'EC2' } @{ $app->{calls} };
  ok $ec2->[1]->{skip_discovery}, 'no stack VPC discovery';
  is $ec2->[1]->{profile}, 'sandbox', 'main profile honored';

  $app->{profile} = 'other';
  $app->{region} = 'us-west-2';
  $app->{no_profile} = 1;
  App::FargateStack::Checker::new_client( $app, 'ECS' );

  is $app->{calls}->[-1]->[1]->{profile}, 'other', 'current profile supplied to adapter';
  is $app->{calls}->[-1]->[1]->{region}, 'us-west-2', 'current region supplied to adapter';
  is $app->{calls}->[-1]->[1]->{no_profile}, 1, 'ambient credentials respected';
};

subtest 'network evidence is scoped to candidate VPCs' => sub {
  my $app = Local::Checker->new;
  my %network;

  $app->{subnets}->[1]->{VpcId} = 'vpc-two';
  is App::FargateStack::Checker::check_vpc_and_subnets( $app, \%network )->{Status}, 'PASS', 'one AZ is sufficient for task candidates';
  is App::FargateStack::Checker::check_alb_subnets( $app, \%network )->{Status}, 'WARN', 'ALB AZs cannot span VPCs';

  $app->{subnets}->[1]->{VpcId} = 'vpc-one';
  is App::FargateStack::Checker::check_vpc_and_subnets( $app, \%network )->{Status}, 'PASS', 'two AZs in one VPC';
  is App::FargateStack::Checker::check_alb_subnets( $app, \%network )->{Status}, 'PASS', 'ALB candidate found';

  $app->{nat}->[0]->{VpcId} = 'vpc-two';
  is App::FargateStack::Checker::check_egress( $app, \%network )->{Status}, 'FAIL', 'NAT in other VPC does not pass';

  $app->{endpoints} = [
    map { { VpcId => 'vpc-one', ServiceName => "com.amazonaws.us-east-1.$_", State => 'available' } }
    qw(ecr.api ecr.dkr logs s3 sqs secretsmanager)
  ];

  my $egress = App::FargateStack::Checker::check_egress( $app, \%network );

  is $egress->{Status}, 'PASS', 'common endpoints in one candidate VPC';
  like $egress->{Detail}, qr/No\savailable\sNAT\sgateway.*vpc-one/xsm, 'no NAT diagnostic';
  like $egress->{Detail}, qr/available\sVPC\sendpoints:.*sqs/xsm, 'optional SQS endpoint reported';
  like $egress->{Detail}, qr/Access\sto\sother\sservices\smay\sbe\sunavailable/xsm, 'connectivity not guaranteed';
  is App::FargateStack::Checker::check_secrets_hint( $app, \%network )->{Status}, 'PASS', 'secret endpoint observed';

  $app->{endpoints}->[-1]->{VpcId} = 'vpc-two';
  is App::FargateStack::Checker::check_egress( $app, \%network )->{Status}, 'FAIL', 'secret endpoint in other VPC does not pass';
  $app->{check_secrets} = 0;
  is App::FargateStack::Checker::check_egress( $app, \%network )->{Status}, 'PASS', 'secrets check disabled';
};

subtest 'PassRole uses real argument names and actual decisions' => sub {
  my $app = Local::Checker->new;
  $app->{args} = ['FargateExampleRole'];

  is App::FargateStack::Checker::check_passrole($app)->{Status}, 'PASS', 'allowed decisions';
  is_deeply $app->{simulations}->[0]->[1], ['arn:aws:iam::123456789012:role/FargateExampleRole'], 'exact role name';

  $app->{decisions} = ['explicitDeny'];
  is App::FargateStack::Checker::check_passrole($app)->{Status}, 'FAIL', 'explicit deny';
  $app->{decisions} = ['implicitDeny'];
  is App::FargateStack::Checker::check_passrole($app)->{Status}, 'WARN', 'implicit deny';
  $app->{decisions} = [];
  is App::FargateStack::Checker::check_passrole($app)->{Status}, 'WARN', 'incomplete simulation';
  $app->{no_identity} = 1;
  is App::FargateStack::Checker::check_passrole($app)->{Status}, 'FAIL', 'identity unavailable';
};

subtest 'exit statuses and skipped checks' => sub {
  my $app = Local::Checker->new;
  $app->{args} = ['FargateExampleRole'];
  $app->{dns} = 0;
  $app->{https} = 0;
  $app->{check_secrets} = 0;

  my @tables;
  no warnings 'redefine';
  local *App::FargateStack::Checker::easy_table = sub {
    my %args = @_;

    push @tables, $args{data};

    return q{};
  };

  is App::FargateStack::Checker::check_fargate_env($app), 0, 'all performed checks pass';
  my %caps = map { $_->{'Service Type'} => $_->{Available} } @{ $tables[1] };
  is $caps{'HTTPS service'}, 'MAYBE', 'ACM not assessed';
  is $caps{'HTTP services'}, 'YES', 'explicitly skipped DNS is not a required check';

  $app->{logs_denied} = 1;
  is App::FargateStack::Checker::check_fargate_env($app), 2, 'failed read returns exit two';
};

subtest 'one-shot tasks in a public subnet' => sub {
  my @workloads = ( 'HTTP services', 'HTTPS service', 'Scheduled tasks', 'Daemon services' );

  my $assess = sub {
    my (%options) = @_;

    my $app = Local::Checker->new;
    @{$app}{ keys %options } = values %options;

    my %network;
    App::FargateStack::Checker::check_vpc_and_subnets( $app, \%network );
    my $egress = App::FargateStack::Checker::check_egress( $app, \%network );

    my @checks = (
      'Credentials', 'VPC/Subnets', 'ECS perms', 'CloudWatch Logs perms', 'iam:PassRole',
      'ALB subnet AZs', 'ELBv2 perms', 'Route 53', 'ACM', 'Events perms'
    );
    my @rows = ( $egress, map { { Check => $_, Status => 'PASS' } } @checks );
    my ($caps) = App::FargateStack::Checker::summarize_capabilities( \@rows, 1, \%network );

    return ( $egress, $caps );
  };

  my $attached = [ { Attachments => [ { VpcId => 'vpc-one' } ] } ];

  my ( $egress, $caps ) = $assess->( nat => [], gateways => $attached );
  is $egress->{Status}, 'FAIL', 'no private egress';
  like $egress->{Detail}, qr/public\ssubnet\sof\svpc-one.*--subnet-id/xsm, 'how to run a one-shot task';
  is $caps->{'One-shot tasks'}, 'MAYBE', 'one-shot task possible';
  is $caps->{$_}, 'NO', "$_ require private egress" foreach @workloads;

  foreach my $gateways ( [], undef, [ { Attachments => [ { VpcId => 'vpc-other' } ] } ] ) {
    ( $egress, $caps ) = $assess->( nat => [], gateways => $gateways );
    is $caps->{'One-shot tasks'}, 'NO', 'no usable internet gateway';
    unlike $egress->{Detail}, qr/subnet-id/xsm, 'no public subnet advice';
  }

  ( $egress, $caps ) = $assess->( gateways => $attached );
  is $caps->{$_}, 'YES', "$_ ready with NAT" foreach 'One-shot tasks', @workloads;
  unlike $egress->{Detail}, qr/subnet-id/xsm, 'no public subnet advice with NAT';
};

done_testing;

1;
