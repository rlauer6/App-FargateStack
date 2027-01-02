#!/usr/bin/env perl

# The script for the smoke tests, without AWS. app-fargatestack is replaced
# by a script that writes down how it was used.

use strict;
use warnings;

use Cwd qw(getcwd);
use English qw(-no_match_vars);
use File::Copy qw(copy);
use File::Temp qw(tempdir);
use Test::More;

my $smoke_tests = getcwd . '/smoke-tests';
my $script      = "$smoke_tests/smoke-test";

plan skip_all => 'smoke tests are not in the distribution'
  if !-f $script;

plan
  skip_all => 'bash required'
  if !grep { -x "$_/bash" } split /:/xsm,
  $ENV{PATH};

my $dir = tempdir( CLEANUP => 1 );
mkdir "$dir/bin"  or die $OS_ERROR;
mkdir "$dir/work" or die $OS_ERROR;

########################################################################
sub write_file {
########################################################################
  my ( $name, $content, $mode ) = @_;

  open my $fh, '>', "$dir/$name" or die $OS_ERROR;
  print {$fh} $content;
  close $fh or die $OS_ERROR;

  return chmod oct( $mode // '0600' ), "$dir/$name";
}

########################################################################
sub read_file {
########################################################################
  my ($name) = @_;

  open my $fh, '<', "$dir/$name" or return q{};
  local $INPUT_RECORD_SEPARATOR = undef;
  my $content = <$fh>;
  close $fh or die $OS_ERROR;

  return $content // q{};
}

write_file( 'bin/app-fargatestack', <<'MOCK', '0700' );
#!/usr/bin/env bash
if [[ "$1" == version ]]; then
    echo "App::FargateStack ${MOCK_VERSION:-1.1.3}"
    exit 0
fi
args="$*"
command=${args#*.yml }
echo "${MOCK_NAME:-new} $command key=${AWS_ACCESS_KEY_ID:-} dns=${AWS_ROUTE53_ACCESS_KEY_ID:-} region=${AWS_REGION:-}" >> "$MOCK_DIR/calls"
case "$command" in
    plan)
        plans=$(grep -c ' plan ' "$MOCK_DIR/calls")
        echo '            dryrun: [yes]'
        if [[ "$plans" == 1 || "$plans" == "${MOCK_CHANGE_IN_PLAN:-}" ]]; then
            echo 'iam: policy: [p] will be replaced...(dryrun)'
            echo 'plan: 1 change will be made'
        elif [[ "$plans" == "${MOCK_COUNT_IN_PLAN:-}" ]]; then
            echo 'plan: 2 changes will be made'
        else
            echo 'plan: no changes'
        fi
        ;;
    run-task*)
        echo 'status: [STOPPED], exit code:[1]'
        exit 1
        ;;
esac
MOCK

write_file( 'bin/app-fargatestack-docker', <<'MOCK', '0700' );
#!/usr/bin/env bash
MOCK_NAME="$AFS_IMAGE" MOCK_VERSION="${MOCK_OLD_VERSION:-1.1.2}" exec app-fargatestack "$@"
MOCK

write_file( 'bin/amazon-credentials', <<'MOCK', '0700' );
#!/usr/bin/env bash
[[ "$2" != missing ]] || exit 1
echo "export ${4:-AWS_}ACCESS_KEY_ID=key-of-$2"
MOCK

########################################################################
sub smoke_test {
########################################################################
  my ( $args, %options ) = @_;

  my $profile = delete $options{profile} // 'sandbox';

  unlink glob "$dir/work/*";
  unlink "$dir/calls";

  write_file( 'work/one.yml', <<"END_OF_YAML" );
---
app:
  name: one
profile: $profile
region: us-east-1
route53:
  profile: dns
tasks:
  one:
    type: task
    image: helloworld:latest
    command: /bin/false
END_OF_YAML

  local @ENV{ keys %options } = values %options;
  local $ENV{PATH}            = "$dir/bin:$ENV{PATH}";
  local $ENV{MOCK_DIR}        = $dir;

  delete local @ENV{qw(AWS_ACCESS_KEY_ID AWS_ROUTE53_ACCESS_KEY_ID AWS_REGION AFS_IMAGE EXPECTED_EXIT)};

  my $output = qx{cd "$dir/work" && bash "$script" $args 2>&1};
  my $status = $CHILD_ERROR >> 8;

  my @calls = map {s/\s+\z//rxsm} split /\n/xsm, read_file('calls');

  return ( $status, $output, @calls );
}

my $NEW = 'key= dns= region=';
my $OLD = 'key=key-of-sandbox dns=key-of-dns region=us-east-1';

subtest 'no changes after apply' => sub {
  my ( $status, $output, @calls ) = smoke_test('one.yml --destroy');

  is $status, 0, 'passes' or diag $output;
  is_deeply \@calls, [ map {"new $_ $NEW"} ( 'plan', 'apply', 'run-task one', 'apply', 'plan', 'destroy' ) ], 'commands';
  like $output, qr/Verified:\sno\schanges.*PASS:\sone/xsm, 'says so';
  ok !-e "$dir/work/one-run.yml", 'copy removed';

  ( $status, $output ) = smoke_test( 'one.yml', MOCK_CHANGE_IN_PLAN => 2 );
  isnt $status, 0, 'fails if there is a change';
  like $output,   qr/should\snot\sshow\sany\schanges:\niam:\spolicy:\s\[p\]\swill\sbe\sreplaced/xsm, 'shows it';
  unlike $output, qr/PASS/xsm,                                                                       'not passed';

  ( $status, $output ) = smoke_test( 'one.yml', MOCK_COUNT_IN_PLAN => 2 );
  isnt $status, 0, 'fails if only the number of resources shows it';
  like $output, qr/should\send\swith:\sno\schanges/xsm, 'says why';
};

subtest 'upgrade' => sub {
  my ( $status, $output, @calls ) = smoke_test('one.yml --from old:image --destroy');

  is $status, 0, 'passes' or diag $output;
  is_deeply \@calls,
    [
    ( map {"old:image $_ $OLD"} qw(plan apply) ),
    ( map {"new $_ $NEW"} ( 'plan', 'plan', 'apply', 'run-task one', 'apply', 'plan', 'destroy' ) )
    ],
    'created by the old version, credentials only for that';
  like $output,                                   qr/Upgrade\sfrom\s1[.]1[.]2\sto\s1[.]1[.]3/xsm, 'versions';
  unlike $output . read_file('work/one-run.log'), qr/key-of/xsm,                                  'credentials not shown';

  ( $status, $output, @calls ) = smoke_test( 'one.yml --destroy --from old:image', MOCK_CHANGE_IN_PLAN => 2 );
  isnt $status,      0, 'fails if the new version would change the stack';
  is scalar(@calls), 3, 'nothing was changed by the new version';

  ( $status, $output, @calls ) = smoke_test( 'one.yml --from old:image', MOCK_OLD_VERSION => '1.1.3' );
  isnt $status, 0, 'same version';
  ok !-e "$dir/work/one-run.yml", 'can be run again';
  like $output, qr/is\sversion\s1[.]1[.]3,\sthe\ssame/xsm, 'says so';
  is scalar(@calls), 0, 'nothing was created';

  ( $status, $output, @calls ) = smoke_test( 'one.yml --from old:image', profile => 'missing' );
  isnt $status, 0, 'no credentials';
  ok !-e "$dir/work/one-run.yml", 'can be run again';
  like $output, qr/no\scredentials\sfor\smissing/xsm, 'says so';
  is scalar(@calls), 0, 'nothing was created';
};

subtest 'usage' => sub {
  foreach my $args ( q{}, '--destroy', 'one.yml --from', 'one.yml --from --destroy', 'one.yml --other', 'one.yml extra' ) {
    my ( $status, $output, @calls ) = smoke_test($args);
    isnt $status, 0, "[$args]";
    like $output, qr/usage:/xsm, 'usage';
    is scalar(@calls), 0, 'nothing was run';
  }

  copy( "$dir/work/one.yml", "$dir/work/two-run.yml" ) or die $OS_ERROR;
  local $ENV{PATH} = "$dir/bin:$ENV{PATH}";
  my $output = qx{cd "$dir/work" && bash "$script" two-run.yml --from old:image 2>&1};
  like $output, qr/--from\screates\sa\snew\sstack/xsm, 'not for a stack that exists';
};

subtest 'network' => sub {
  # a copy of the script, because it uses the network-probe beside it
  copy( $script,                          "$dir/smoke-test" )        or die $OS_ERROR;
  copy( "$smoke_tests/network-smoke.yml", "$dir/network-smoke.yml" ) or die $OS_ERROR;

  write_file( 'network-probe', <<'MOCK', '0700' );
#!/usr/bin/env bash
echo "probe $2" >> "$MOCK_DIR/calls"
case "$2" in
    allow) touch "$MOCK_DIR/allowed" ;;
    deny) rm -f "$MOCK_DIR/allowed" ;;
esac
[[ "$2" != "${MOCK_PROBE_FAILS:-}" ]]
MOCK

  write_file( 'bin/app-fargatestack', <<'MOCK', '0700' );
#!/usr/bin/env perl
use strict;
use warnings;
use YAML qw(LoadFile);

my ( undef, undef, $file, $command, @args ) = @ARGV;
my $dir     = $ENV{MOCK_DIR};
my $config  = LoadFile($file);
my $has_key = exists $config->{alb}->{security_groups};
my $task    = $config->{tasks}->{'lps-smoke-network'};
my $groups  = join q{,}, @{ $task->{security_groups} // [] };

sub state_file {
  my ( $name, $value ) = @_;

  if ( defined $value ) {
    open my $fh, '>', "$dir/$name" or die;
    print {$fh} $value;
    return close $fh;
  }

  open my $fh, '<', "$dir/$name" or return q{};
  return scalar(<$fh>) // q{};
}

open my $calls, '>>', "$dir/calls" or die;
print {$calls} join( q{ }, $command, @args ), "\n";

if ( $command eq 'plan' ) {
  print "plan: no changes\n";
  print "NOBODY CAN USE IT.\n" if $has_key;
  print "http-service: the load balancer is still restricted\n" if !$has_key && -e "$dir/restricted";
  print "Run update-service lps-smoke-network to change them.\n" if state_file('service') ne $groups;
}
elsif ( $command eq 'apply' ) {
  print "http-service: route53 is false. Your DNS needs this record: lps-smoke-network.example.com CNAME alb.example.net\n";
  state_file( restricted => 1 ) if $has_key && !$ENV{MOCK_STAYS_OPEN};
}
elsif ( $command eq 'update-service' ) {
  state_file( service => $groups );
}
elsif ( $command eq 'start-service' ) { state_file( count => $args[1] ); }
elsif ( $command eq 'stop-service' )  { state_file( count => 0 ); }
elsif ( $command eq 'status' ) {
  my $count = state_file('count');
  print "Running:[$count] Pending:[0] Desired:[$count]\n";
}
MOCK

  write_file( 'bin/dig',  "#!/usr/bin/env bash\n[[ \"\$*\" == *' alb.example.net A' ]] && echo 10.0.0.1\n", '0700' );
  write_file( 'bin/curl', <<'MOCK',                                                                         '0700' );
#!/usr/bin/env bash
[[ "$*" == *'--resolve lps-smoke-network.example.com:80:10.0.0.1'* ]] || exit 6
if [[ -e "$MOCK_DIR/restricted" && ! -e "$MOCK_DIR/allowed" ]]; then
    printf 000
    exit 28
fi
printf 200
MOCK

  my $run = sub {
    my (%options) = @_;

    unlink map {"$dir/$_"} qw(calls restricted allowed service count network-smoke-run.yml);

    local @ENV{ keys %options } = values %options;
    local $ENV{PATH}            = "$dir/bin:$ENV{PATH}";
    local $ENV{MOCK_DIR}        = $dir;
    local $ENV{SMOKE_TIMEOUT}   = 1;
    local $ENV{POLL_INTERVAL}   = 1;

    my $output = qx{cd "$dir" && bash ./smoke-test network-smoke.yml --destroy 2>&1};

    return ( $CHILD_ERROR >> 8, $output, split /\n/xsm, read_file('calls') );
  };

  my ( $status, $output, @calls ) = $run->();
  is $status, 0, 'passes' or diag $output;
  is_deeply [ grep {/probe|update-service|destroy/xsm} @calls ],
    [
    'probe create', 'probe allow', 'probe deny', 'probe allow',
    'update-service lps-smoke-network',
    'probe attached',
    'update-service lps-smoke-network',
    'probe detached',
    'destroy', 'probe delete',
    ],
    'steps';
  is_deeply [ $output =~ /^Verified:\s(open|closed)$/gxsm ], [qw(open closed open closed open open open)], 'who can use it';
  like $output, qr/PASS:\slps-smoke-network\s[(]network[)]/xsm, 'type';

  ( $status, $output, @calls ) = $run->( MOCK_STAYS_OPEN => 1 );
  isnt $status, 0, 'fails if it stays open';
  like $output, qr/load\sbalancer\sshould\sbe\sclosed/xsm, 'says so';
  ok !( grep { $_ eq 'destroy' } @calls ), 'the stack is kept';

  ( $status, $output ) = $run->( MOCK_PROBE_FAILS => 'attached' );
  isnt $status, 0, 'fails if the probe does';
};

subtest 'role' => sub {
  copy( "$smoke_tests/role-smoke.yml", "$dir/role-smoke.yml" ) or die $OS_ERROR;

  write_file( 'role-probe', <<'MOCK', '0700' );
#!/usr/bin/env bash
echo "probe $2" >> "$MOCK_DIR/calls"
[[ "$2" != "${MOCK_PROBE_FAILS:-}" ]]
MOCK

  # shared: the secret is in the policy of the shared role
  write_file( 'bin/app-fargatestack', <<'MOCK', '0700' );
#!/usr/bin/env perl
use strict;
use warnings;
use YAML qw(LoadFile DumpFile);

my ( undef, undef, $file, $command, @args ) = @ARGV;
my $state_file = "$ENV{MOCK_DIR}/state.yml";

my $state = -e $state_file ? LoadFile($state_file) : { service => 'shared', list => 'none', secret => 0, count => 0 };
my $task  = LoadFile($file)->{tasks}->{'lps-smoke-role'};
my $list  = $task->{policies} ? join q{,}, @{ $task->{policies} } : 'none';
my $role  = $list eq 'none' ? 'shared' : 'own';

open my $calls, '>>', "$ENV{MOCK_DIR}/calls" or die;
print {$calls} join( q{ }, $command, @args ), "\n";

my $keeps  = $role eq 'own' && $state->{service} eq 'shared' && !$ENV{MOCK_LOSES_SECRET};
my $secret = $role eq 'shared' || $keeps ? 1 : 0;

if ( $command eq 'plan' ) {
  my $changes = ( $list ne $state->{list} ) + ( $secret != $state->{secret} );
  $state->{had_own} ||= $state->{list} ne 'none';

  print "will no longer have: bucket. Add\n" if $keeps;
  print "the shared role keeps the secrets\n" if $keeps;
  print "Run update-service lps-smoke-role to change it.\n" if $state->{service} ne $role;
  print "changes take effect at once\n" if $state->{service} eq 'own' && $role eq 'own' && $list ne $state->{list};
  print "is no longer needed\n" if $state->{had_own} && $role eq 'shared' && $state->{service} eq 'shared';
  printf "plan: %s\n", !$changes ? 'no changes' : $changes == 1 ? '1 change will be made' : "$changes changes will be made";
}
elsif ( $command eq 'apply' )          { @{$state}{qw(list secret)} = ( $list, $secret ); }
elsif ( $command eq 'update-service' ) { $state->{service} = $role; }
elsif ( $command eq 'start-service' )  { $state->{count}   = $args[1]; }
elsif ( $command eq 'stop-service' )   { $state->{count}   = 0; }
elsif ( $command eq 'status' )         { print "Running:[$state->{count}] Pending:[0] Desired:[$state->{count}]\n"; }

DumpFile( $state_file, $state );
MOCK

  my $run = sub {
    my (%options) = @_;

    unlink map {"$dir/$_"} qw(calls state.yml role-smoke-run.yml);

    local @ENV{ keys %options } = values %options;
    local $ENV{PATH}            = "$dir/bin:$ENV{PATH}";
    local $ENV{MOCK_DIR}        = $dir;
    local $ENV{SMOKE_TIMEOUT}   = 1;
    local $ENV{POLL_INTERVAL}   = 1;

    my $output = qx{cd "$dir" && bash ./smoke-test role-smoke.yml --destroy 2>&1};

    return ( $CHILD_ERROR >> 8, $output, split /\n/xsm, read_file('calls') );
  };

  my ( $status, $output, @calls ) = $run->();
  is $status,   0,              'passes' or diag $output;
  is $calls[0], 'probe create', 'the secret first';
  is_deeply [ grep {/probe|apply|update-service|destroy/xsm} @calls ],
    [
    'probe create',
    'apply',
    'probe shared',
    'apply',
    'probe both',
    'update-service lps-smoke-role',
    'probe updated',
    'apply',
    'probe own',
    'apply',
    'probe managed',
    'apply',
    'update-service lps-smoke-role',
    'probe shared',
    'destroy',
    'probe gone',
    'probe delete',
    ],
    'steps';
  like $output, qr/PASS:\slps-smoke-role\s[(]role[)]/xsm, 'type';
  ok !-e "$dir/role-smoke-run.yml", 'copy removed';

  ( $status, $output, @calls ) = $run->( MOCK_LOSES_SECRET => 1 );
  isnt $status, 0, 'fails if the secret is removed at once';
  ok !( grep { $_ eq 'destroy' } @calls ), 'the stack is kept';

  foreach my $action (qw(shared both updated own managed gone)) {
    ( $status, $output ) = $run->( MOCK_PROBE_FAILS => $action );
    isnt $status, 0, "fails if the probe does: $action";
  }

  ( $status, $output, @calls ) = $run->( MOCK_PROBE_FAILS => 'create' );
  isnt $status, 0, 'no secret';
  is_deeply \@calls, ['probe create'], 'nothing else was created';
  ok !-e "$dir/role-smoke-run.yml", 'can be run again';
};

done_testing;
