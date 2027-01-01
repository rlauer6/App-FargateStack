#!/usr/bin/env perl

# YAML.pm reads false as text, which is true for Perl. Every setting that can
# be turned off has to be read with resource_boolean.

use strict;
use warnings;

use App::FargateStack::Builder;
use App::FargateStack::Builder::EFS;
use App::FargateStack::Builder::HTTPService;
use App::FargateStack::Builder::S3Bucket;
use English qw(-no_match_vars);
use Test::More;
use YAML qw(Load Dump);

our ( @opened, @listeners, @log );

{

  package Local::AWS;

  sub new                              { return bless {}, shift; }
  sub check_result                     { return 1; }
  sub describe_security_group          { return { GroupId => 'sg-alb' }; }
  sub authorize_security_group_ingress { my ( $self, %args ) = @_; push @main::opened, $args{port}; return 1; }
  sub create_listener                  { my ( $self, %args ) = @_; push @main::listeners, $args{port}; return {}; }
  sub fetch_rules_by_domain            { return [ { RuleArn => 'arn:rule' } ]; }
  sub find_alb                         { die "looked for an ALB\n"; }
  sub get_error                        { return q{}; }
  sub describe_target_groups           { return [ { TargetGroupArn => 'arn:tg' } ]; }
  sub describe_listeners               { return [ { Port           => 80, ListenerArn => 'arn:80' } ]; }
  sub describe_rules                   { return []; }

  package Local::Stack;

  use Role::Tiny::With;

  with 'App::FargateStack::Builder::HTTPService';
  with 'App::FargateStack::Builder::S3Bucket';

  sub new { my ( $class, $yaml ) = @_; return bless { dryrun => q{}, config => YAML::Load($yaml) }, $class; }

  sub common_args {
    my ( $self, @keys ) = @_;

    my %values = ( %{ $self->{config} }, config => $self->{config}, dryrun => $self->{dryrun} );

    return @values{@keys};
  }

  sub get_config              { return shift->{config}; }
  sub get_http                { return 'web'; }
  sub is_https                { return 1; }
  sub has_https_service       { return 'web'; }
  sub get_create_alb          { return; }
  sub create_default          { return 'default'; }
  sub get_elbv2               { return Local::AWS->new; }
  sub fetch_elbv2             { return Local::AWS->new; }
  sub fetch_ec2               { return Local::AWS->new; }
  sub fetch_efs               { return Local::AWS->new; }
  sub fetch_listeners_by_port { return; }
  sub select_alb_subnets      { return [qw(subnet-1 subnet-2)]; }
  sub inc_required_resources  { return; }
  sub inc_existing_resources  { return; }
  sub log_debug               { return; }
  sub log_trace               { return; }
  sub log_info                { return; }
  sub log_warn                { my ( $self, $format, @args ) = @_; push @main::log, sprintf $format, @args; return; }
  sub log_error               { my ( $self, $format, @args ) = @_; push @main::log, sprintf $format, @args; return; }
}

########################################################################
sub stack {
########################################################################
  my ( $section, $setting ) = @_;

  @opened = @listeners = @log = ();

  return Local::Stack->new(<<"END_OF_YAML");
domain: app.example.com
app:
  name: demo
alb:
  type: public
  port: 443
@{[ $section eq 'alb' ? "  $setting" : q{} ]}
bucket:
  name: reports
@{[ $section eq 'bucket' ? "  $setting" : q{} ]}
security_groups: {}
certificate:
  arn: arn:certificate
tasks:
  web:
    type: https
    target_group_arn: arn:tg
END_OF_YAML
}

my @VALUES = ( [ 'true', 1 ], [ 1, 1 ], [ 'false', 0 ], [ 0, 0 ] );

foreach my $test (@VALUES) {
  my ( $value, $is_on ) = @{$test};

  subtest "alb.redirect_80: $value" => sub {
    my $stack = stack( alb => "redirect_80: $value" );
    App::FargateStack::Builder::configure_alb($stack);

    $stack->create_alb_security_group;
    is_deeply [ sort @opened ], $is_on ? [ 443, 80 ] : [443], 'ports that are open';

    is_deeply [ $stack->_alb_ports ], $is_on ? [ 443, 80 ] : [443], 'ports of the load balancer';

    $stack->{config}->{alb}->{arn} = 'arn:alb';
    $stack->create_listeners;
    is_deeply [ sort @listeners ], $is_on ? [ 443, 80 ] : [443], 'listeners';

    like Dump( $stack->{config} ), qr/redirect_80:\s$value\n/xsm, 'saved as it was written';
  };

  subtest "alb.create: $value" => sub {
    my $stack = stack( alb => "create: $value" );
    $stack->{dryrun} = '(dryrun)';
    App::FargateStack::Builder::configure_alb($stack);

    eval { $stack->create_alb; };
    is scalar( grep {/creation\sforced/xsm} @log ), $is_on,     'creation forced';
    is scalar( grep {/looking\sfor/xsm} @log ),     1 - $is_on, 'looks for one';
  };

  subtest "bucket.readonly: $value" => sub {
    my $policy = stack( bucket => "readonly: $value" )->add_bucket_policy;
    is_deeply $policy->[0]->{Action}, $is_on ? ['s3:GetObject'] : [qw(s3:GetObject s3:PutObject)], 'permissions';
  };

  subtest "efs.authorize_ingress: $value" => sub {
    my $stack = stack( q{}, q{} );
    my $efs   = Load("id: fs-1\nauthorize_ingress: $value\n");

    $stack->{config}->{security_groups}->{fargate}->{group_id} = 'sg-task';
    $stack->{config}->{tasks}->{job} = { type => 'task', efs => $efs };

    App::FargateStack::Builder::_purge_task_config( $stack, 'job' );

    is exists $stack->{config}->{security_groups}->{fargate}->{efs_ingress} ? 1 : 0, $is_on, 'rules to revoke later';
  };
}

subtest 'not valid' => sub {
  foreach my $name (qw(redirect_80 create)) {
    ok !eval { App::FargateStack::Builder::configure_alb( stack( alb => "$name: no" ) ); return 1; }, $name;
    like $EVAL_ERROR, qr/$name\smust\sbe\strue\sor\sfalse/xsm, 'says why';
  }

  ok !eval { stack( bucket => 'readonly: no' )->build_bucket; return 1; }, 'readonly';
  like $EVAL_ERROR, qr/readonly\smust\sbe\strue\sor\sfalse/xsm, 'says why';

  ok !eval {
    App::FargateStack::Builder::EFS::add_volumes( stack( q{}, q{} ), { efs => { id => 'fs-1', authorize_ingress => 'no' } } );
    return 1;
  }, 'authorize_ingress';
  like $EVAL_ERROR, qr/authorize_ingress\smust\sbe\strue\sor\sfalse/xsm, 'says why';
};

done_testing;
