#!/usr/bin/env perl

use strict;
use warnings;

use Cwd qw(getcwd abs_path);
use English qw(-no_match_vars);
use File::Temp qw(tempdir);
use IPC::Open3 qw(open3);
use JSON;
use Symbol qw(gensym);
use Test::More;
use YAML qw(Load LoadFile);

my @inc = map { ( '-I', abs_path($_) // $_ ) } grep { !ref $_ } @INC;
my $source = <<'PERL';
use App::FargateStack;
no warnings qw(redefine once);
local *App::FargateStack::fetch_sts = sub { die 'unexpected STS call' };
local *App::FargateStack::fetch_ecr = sub { die 'unexpected ECR call' };
local *App::FargateStack::fetch_option_defaults = sub { die 'unexpected history access' };
local *App::FargateStack::_init_defaults = sub { die 'unexpected AWS defaults' };
local *Amazon::Credentials::new = sub { die 'unexpected credential lookup' };
exit App::FargateStack->main;
PERL

########################################################################
sub invoke {
########################################################################
  my (@args) = @_;

  my $stderr = gensym;
  my $pid = open3( my $stdin, my $stdout, $stderr, $EXECUTABLE_NAME, @inc, '-e', $source, '--', @args );

  close $stdin;
  my ( $output, $error );
  {
    local $INPUT_RECORD_SEPARATOR;
    $output = <$stdout>;
    $error  = <$stderr>;
  }
  close $stdout;
  close $stderr;
  waitpid $pid, 0;

  return ( $CHILD_ERROR >> 8, $output // q{}, $error // q{} );
}

########################################################################
sub defaults {
########################################################################
  open my $fh, '<', '.fargatestack/defaults.json' or die $OS_ERROR;
  local $INPUT_RECORD_SEPARATOR;

  return JSON->new->decode(<$fh>);
}

my $cwd = getcwd;
my $dir = tempdir( CLEANUP => 1 );
chdir $dir or die $OS_ERROR;
local $ENV{HOME} = $dir;
local $ENV{AWS_PROFILE} = 'ambient';
local $ENV{AWS_REGION} = 'us-west-2';
local $ENV{AWS_DEFAULT_REGION} = 'us-west-1';

subtest 'offline and explicit options' => sub {
  my ( $status, $output ) = invoke(qw(create-stack demo task:hello image:helloworld));

  is $status, 0, 'offline command succeeds';
  is_deeply Load($output), {
    app => { name => 'demo' },
    tasks => { hello => { type => 'task', image => 'helloworld' } },
  }, 'minimal stub; no ambient AWS defaults';
  is_deeply LoadFile('demo.yml'), Load($output), 'file and stdout agree';
  is_deeply defaults(), { config => 'demo.yml' }, 'only the configuration filename is remembered';

  ( $status, $output ) = invoke(
    qw(--profile sandbox --region us-east-1 --dns-profile prod --no-update create-stack web https:frontend),
    'image:registry.example:5000/team/web@sha256:abc', 'domain:example.com',
  );
  is $status, 0, 'explicit options';
  is_deeply Load($output), {
    app => { name => 'web' },
    profile => 'sandbox',
    region => 'us-east-1',
    route53 => { profile => 'prod' },
    domain => 'example.com',
    tasks => { frontend => { type => 'https', image => 'registry.example:5000/team/web@sha256:abc' } },
  }, 'canonical DNS profile and verbatim image';
  ok !-e 'web.yml', 'no-update does not write';
  is_deeply defaults(), { config => 'demo.yml' }, 'no-update does not change defaults';
};

subtest 'workload clauses and environment' => sub {
  my ( $status, $output ) = invoke(
    qw(--no-update create-stack mixed task:job image:hello:latest env:RUN_ONCE=1
       daemon:worker image:worker env:LOG_LEVEL=debug env:EMPTY=),
    'env:URL=https://example.com:8443/a?x=a=b', 'environment:LOG_LEVEL=info', 'env:TEXT= spaces ',
    'scheduled:report', 'image:report:v2', 'schedule:cron(0 10 * * ? *)',
    'http:web', 'image:nginx', 'domain:example.com', 'autoscaling:cpu=0',
  );
  is $status, 0, 'mixed workloads';
  my $config = Load($output);
  is $config->{tasks}->{job}->{image}, 'hello:latest', 'tag unchanged';
  is_deeply $config->{tasks}->{worker}->{environment}, {
    LOG_LEVEL => 'info', EMPTY => q{}, URL => 'https://example.com:8443/a?x=a=b', TEXT => ' spaces ',
  }, 'environment values accumulated, including empty and separators';
  is $config->{tasks}->{report}->{type}, 'task', 'scheduled translates to task';
  is $config->{tasks}->{report}->{schedule}, 'cron(0 10 * * ? *)', 'schedule preserved';
  is $config->{tasks}->{web}->{autoscaling}->{cpu}, 0, 'explicit zero preserved for downstream validation';

  ( $status, $output ) = invoke(
    qw(--no-update create-stack https:website image:web domain:example.com),
    'waf:base,sql,-admin', 'autoscaling:requests=400',
  );
  is $status, 0, 'legacy omitted app name';
  $config = Load($output);
  is $config->{app}->{name}, 'website', 'name inferred from clause';
  is_deeply $config->{alb}->{waf}->{managed_rules}, [qw(base sql -admin)], 'WAF shorthand preserved';
  is $config->{tasks}->{website}->{autoscaling}->{requests}, 400, 'requests shorthand';

  ( $status, $output ) = invoke(qw(--no-update create-stack web https:a image:a domain:a.example https:b image:b domain:b.example));
  is $status, 0, 'multiple web services left for downstream validation';
  is scalar keys %{ Load($output)->{tasks} }, 2, 'both task declarations represented';
};

subtest 'filename and history' => sub {
  open my $fh, '>', '.fargatestack/defaults.json' or die $OS_ERROR;
  print {$fh} '{"config":"history.yml","profile":"old","region":"old","route53_profile":"old","max_events":9}';
  close $fh;

  open $fh, '>', 'history.yml' or die $OS_ERROR;
  print {$fh} "keep\n";
  close $fh;

  my ( $status, $output, $error ) = invoke(qw(create-stack safe task:job image:one));
  is $status, 0, 'ignores history';
  ok -e 'safe.yml', 'default filename derived from app';
  ok !exists Load($output)->{profile}, 'history did not supply profile';
  is_deeply defaults(), { config => 'safe.yml', max_events => 9 }, 'previous stack credentials discarded';

  ( $status, $output, $error ) = invoke(qw(create-stack safe task:job image:two));
  isnt $status, 0, 'refuses overwrite';
  like "$output$error", qr/already\sexists/xsm, 'overwrite diagnostic';
  is LoadFile('safe.yml')->{tasks}->{job}->{image}, 'one', 'existing config unchanged';

  ( $status, $output ) = invoke(qw(--force create-stack safe task:job image:two));
  is $status, 0, 'force permits overwrite';
  is LoadFile('safe.yml')->{tasks}->{job}->{image}, 'two', 'new config written';

  ( $status, $output ) = invoke(qw(--config explicit.yml create-stack other task:job image:three));
  is $status, 0, 'explicit output filename';
  ok -e 'explicit.yml', 'explicit file written';
  ok !-e 'other.yml', 'default file not written';

  ( $status, $output ) = invoke(qw(--no-update create-stack safe task:job image:four));
  is $status, 0, 'no-update permits stdout even if filename exists';
  is Load($output)->{tasks}->{job}->{image}, 'four', 'new stub on stdout';
  is LoadFile('safe.yml')->{tasks}->{job}->{image}, 'two', 'file untouched';

  is defaults()->{config}, 'explicit.yml', 'explicit filename remembered';

  ( $status, $output ) = invoke(qw(--no-history create-stack private task:job image:five));
  is $status, 0, 'no-history';
  is defaults()->{config}, 'explicit.yml', 'defaults unchanged with no-history';

  ( $status, $output ) = invoke(
    qw(--profile sandbox --region us-east-2 --dns-profile prod create-stack named task:job image:six));
  is_deeply defaults(), {
    config => 'named.yml', profile => 'sandbox', region => 'us-east-2', route53_profile => 'prod', max_events => 9,
  }, 'explicit options remembered';

  # The next command must select the new stack without --config.
  {
    local $ENV{AWS_PROFILE};
    my $next = `$EXECUTABLE_NAME @{[ map { "'$_'" } @inc ]} -MApp::FargateStack -e 'exit App::FargateStack->main' -- state 2>&1`;
    like $next, qr/named[.]yml/xsm, 'following command uses the new configuration';
    like $next, qr/sandbox/xsm, 'following command uses the explicit profile';
    like $next, qr/Current\sDefaults:\snamed\b/xsm, 'state identifies the configuration';
    unlike $next, qr/uninitialized/xsm, 'no warnings';

    $next = `$EXECUTABLE_NAME @{[ map { "'$_'" } @inc ]} -MApp::FargateStack -e 'exit App::FargateStack->main' -- state safe 2>&1`;
    like $next, qr/Current\sDefaults:\ssafe\b/xsm, 'extension is optional when selecting a configuration';
    like defaults()->{config}, qr{/safe[.]yml\z}xsm, 'selected configuration saved';
  }

  # A stub that was written is a success even if defaults cannot be saved.
  unlink '.fargatestack/defaults.json' or die $OS_ERROR;
  mkdir '.fargatestack/defaults.json' or die $OS_ERROR;
  ( $status, $output, $error ) = invoke(qw(create-stack unsaved task:job image:seven));
  is $status, 0, 'failure to save defaults is not fatal';
  ok -e 'unsaved.yml', 'stub written';
  like $error, qr/could\snot\ssave/xsm, 'warning displayed';
  rmdir '.fargatestack/defaults.json' or die $OS_ERROR;

  open $fh, '<', 'history.yml' or die $OS_ERROR;
  is scalar <$fh>, "keep\n", 'old configuration untouched';
  close $fh;
};

subtest 'inconsistent input' => sub {
  my @cases = (
    [ [], qr/application\sname/xsm ],
    [ [qw(bad)], qr/at\sleast\sone\stask/xsm ],
    [ [qw(bad task: image:web)], qr/task\sname\srequired/xsm ],
    [ [qw(bad task:worker)], qr/does\snot\shave\san\simage/xsm ],
    [ [qw(bad task:worker image:)], qr/does\snot\shave\san\simage/xsm ],
    [ [qw(bad task:worker image:web task:worker image:other)], qr/duplicate\stask/xsm ],
    [ [qw(bad task:worker image:web daemon:worker image:other)], qr/duplicate\stask/xsm ],
    [ [qw(bad task:worker image:web typo:option)], qr/unrecognized\soption/xsm ],
    [ [qw(bad task:worker image:web typo)], qr/expected\skey:value/xsm ],
    [ [qw(bad task:worker image:web image:other)], qr/duplicate\soption/xsm ],
    [ [qw(bad task:worker image:web env:)], qr/malformed\senvironment/xsm ],
    [ [qw(bad task:worker image:web env:NAME)], qr/malformed\senvironment/xsm ],
    [ [qw(bad task:worker image:web env:=value)], qr/malformed\senvironment/xsm ],
    [ [qw(bad scheduled:worker image:web)], qr/must\shave\sa\sschedule/xsm ],
    [ [qw(bad https:worker image:web)], qr/must\shave\sa\sdomain/xsm ],
    [ [qw(bad task:worker image:web domain:example.com)], qr/domain\sis\sonly/xsm ],
    [ [qw(bad daemon:worker image:web schedule:rate(1))], qr/schedule\sis\sonly/xsm ],
    [ [qw(bad daemon:worker image:web autoscaling:requests)], qr/requests\scan\sonly/xsm ],
    [ [qw(bad http:worker image:web domain:example.com waf:default)], qr/waf\soption\sis\sonly/xsm ],
  );

  foreach my $case (@cases) {
    my ( $args, $expected ) = @{$case};
    my ( $status, $output, $error ) = invoke( 'create-stack', @{$args} );

    isnt $status, 0, 'invalid input rejected';
    like "$output$error", $expected, 'diagnostic';
    ok !-e 'bad.yml', 'no partial stub';
  }
};

chdir $cwd or die $OS_ERROR;

done_testing;

1;
