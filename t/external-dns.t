#!/usr/bin/env perl

# route53: false is for DNS that is managed somewhere else. Nothing in
# Route 53 may be used then.

use strict;
use warnings;

use App::FargateStack::Builder;
use App::FargateStack::Builder::Certificate;
use App::FargateStack::Builder::HTTPService;
use App::FargateStack::Checker;
use App::FargateStack::Init;
use App::FargateStack::Ownership qw(external_dns route53_config);
use English qw(-no_match_vars);
use Test::More;
use YAML qw(Load Dump);

our ( @log, %acm );

my $ARN = 'arn:aws:acm:us-east-1:123456789012:certificate/example';

{

  package Local::AWS;

  sub new                    { return bless {}, shift; }
  sub list_certificates      { return $main::acm{list}; }
  sub describe_load_balancer { return { DNSName => 'demo-alb-1.us-east-1.elb.amazonaws.com' }; }

  sub describe_certificate {
    my ( $self, $arn ) = @_;

    $self->{missing} = !$main::acm{certificate};

    return $main::acm{certificate};
  }

  sub check_result { return shift->{missing} ? 0 : 1; }

  package Local::Stack;

  use Role::Tiny::With;

  with 'App::FargateStack::Init';
  with 'App::FargateStack::Builder::Certificate';
  with 'App::FargateStack::Builder::HTTPService';

  sub new {
    my ( $class, $yaml, %options ) = @_;

    my $self = bless { command => 'plan', dryrun => '(dryrun)', http => 'web', %options }, $class;
    $self->{config} = YAML::Load($yaml);

    return $self;
  }

  sub common_args {
    my ( $self, @keys ) = @_;

    my %values = ( %{ $self->{config} }, config => $self->{config}, dryrun => $self->{dryrun} );

    return @values{@keys};
  }

  our $AUTOLOAD;

  sub AUTOLOAD {
    my ( $self, @args ) = @_;

    my ( $action, $name ) = $AUTOLOAD =~ /::(get|set)_(\w+)\z/xsm;

    return
      if $AUTOLOAD =~ /::DESTROY\z/xsm;

    die "unexpected method $AUTOLOAD\n"
      if !$action;

    return $action eq 'set' ? $self->{$name} = $args[0] : $self->{$name};
  }

  sub command           { return shift->{command}; }
  sub get_region        { return 'us-east-1'; }
  sub has_https_service { my ($self) = @_; return $self->{config}->{tasks}->{web}->{type} eq 'https' ? 'web' : undef; }
  sub fetch_acm         { return Local::AWS->new; }
  sub fetch_elbv2       { return Local::AWS->new; }
  sub fetch_route53     { my ($self) = @_; $self->{used}++; return; }
  sub log_debug         { return; }
  sub log_trace         { return; }
  sub log_info          { return; }
  sub log_warn          { my ( $self, $format, @args ) = @_; push @main::log, sprintf $format, @args; return; }
}

########################################################################
sub stack {
########################################################################
  my ( $yaml, %options ) = @_;

  @log = ();

  my $type = delete $options{type} // 'https';

  return Local::Stack->new( <<"END_OF_YAML", %options );
domain: app.example.com
app:
  name: demo
alb: {}
tasks:
  web:
    type: $type
$yaml
END_OF_YAML
}

subtest 'setting' => sub {
  foreach my $test ( [ 'false', 1 ], [ 0, 1 ], [ 'true', 0 ], [ q{}, 0 ], [ "\n  profile: dns", 0, 'dns' ], ) {
    my ( $value, $external, $profile ) = @{$test};
    my $config = Load("app: {}\nroute53: $value\n");

    is external_dns($config),              $external, "external_dns [$value]";
    is route53_config($config)->{profile}, $profile,  'profile';
  }

  is external_dns( {} ),  0, 'not configured';
  is external_dns(undef), 0, 'no configuration';

  ok !eval { external_dns( Load("route53: no\n") ); return 1; }, 'no';
  like $EVAL_ERROR, qr/route53\smust\sbe\strue\sor\sfalse/xsm, 'says why';
};

subtest 'start of a command' => sub {
  foreach my $command (qw(plan apply destroy delete-http-service)) {
    my $stack = stack( 'route53: false', command => $command, route53_profile => 'dns' );
    $stack->_init_route53;
    ok !$stack->{used}, "$command does not use Route 53";
    like Dump( $stack->{config} ), qr/^route53:\sfalse$/xsm, 'configuration not changed';
  }

  my $stack = stack( 'route53: false', command => 'list-zones', route53_profile => 'dns' );
  $stack->_init_route53;
  ok $stack->{used}, 'list-zones does';
  is $stack->{config}->{route53}, 'false', 'configuration not changed';

  $stack = stack( 'route53: true', http => undef );
  $stack->_init_route53;
  ok $stack->{used}, 'true is the default';
  is ref $stack->{config}->{route53}, 'HASH', 'section';
};

subtest 'certificate' => sub {
  my %issued = ( Status => 'ISSUED', DomainName => 'app.example.com', CertificateArn => $ARN );

  foreach my $test (
    [ 'found by name',     q{},  \%issued ],
    [ 'configured',        $ARN, \%issued ],
    [ 'wildcard',          $ARN, { %issued, DomainName => '*.example.com' } ],
    [ 'alternative name',  $ARN, { %issued, DomainName => 'x.org', SubjectAlternativeNames => [qw(x.org APP.example.com)] } ],
    [ 'not found by name', q{},  undef, qr/no\scertificate\sfor\s\[app[.]example[.]com\]\sfound\sin\s\[us-east-1\]/xsm ],
    [ 'ARN not found',     $ARN, undef, qr/\]\snot\sfound\sin\s\[us-east-1\]/xsm ],
    [ 'not issued',        $ARN, { %issued, Status => 'PENDING_VALIDATION' },  qr/has\sstatus\s\[PENDING_VALIDATION\]/xsm ],
    [ 'expired',           q{},  { %issued, Status => 'EXPIRED' },             qr/has\sstatus\s\[EXPIRED\]/xsm ],
    [ 'another name',      $ARN, { %issued, DomainName => 'www.example.com' }, qr/is\sfor\s\[www[.]example[.]com\],\snot/xsm ],
    [ 'wildcard, one level', $ARN, { %issued, DomainName => '*.com' },         qr/is\sfor/xsm ],
  ) {
    my ( $name, $arn, $certificate, $error ) = @{$test};

    %acm = ( certificate => $certificate, list => $arn || !$certificate ? [] : [$certificate] );

    my $stack  = stack( $arn ? "route53: false\ncertificate:\n  arn: $arn" : 'route53: false' );
    my $result = eval { return $stack->check_external_certificate; };

    if ($error) {
      like $EVAL_ERROR,   $error,                   $name;
      unlike $EVAL_ERROR, qr/\sat\s\S+\sline\s/xsm, 'no line number';
    }
    else {
      is $EVAL_ERROR, q{}, $name;
      ok $result, 'valid';
    }

    ok !$stack->{used}, 'Route 53 not used';
  }

  %acm = ( list => [] );
  ok stack( 'route53: false', type => 'http' )->check_external_certificate, 'not needed for http';
};

subtest 'DNS record' => sub {
  my $stack = stack('route53: false');
  $stack->create_alias;
  is_deeply \@log,
    ['http-service: route53 is false. apply will show the record that your DNS needs for [app.example.com]...(dryrun)'],
    'first plan';

  foreach my $dryrun ( '(dryrun)', q{} ) {
    $stack = stack( 'route53: false', dryrun => $dryrun );
    $stack->{config}->{alb}->{arn} = 'arn:alb';
    $stack->create_alias;
    is_deeply \@log,
      [   'http-service: route53 is false. Your DNS needs this record: '
        . 'app.example.com CNAME demo-alb-1.us-east-1.elb.amazonaws.com' ], 'shown ' . ( $dryrun || 'by apply' );
    ok !$stack->{used}, 'Route 53 not used';
  }
};

subtest 'teardown' => sub {
  my $stack = stack('route53: false');

  local $App::FargateStack::Builder::TEARDOWN_REPORT = {};
  App::FargateStack::Builder::_delete_alias_record( $stack, 1 );

  my $report = $App::FargateStack::Builder::TEARDOWN_REPORT;
  is $report->{'DNS record'}->{'app.example.com'}->{Status}, 'Retained', 'in the report';
  like "@log", qr/remove\sthe\srecord\sfor\s\[app[.]example[.]com\]\sfrom\syour\sDNS/xsm, 'says so';
  ok !$stack->{used}, 'Route 53 not used';
};

subtest 'check-permissions' => sub {
  is App::FargateStack::Checker::dns_profile( stack('route53: false') ), 'not used', 'profile';
};

done_testing;
