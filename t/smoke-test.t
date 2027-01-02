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

my $script = getcwd . '/smoke-tests/smoke-test';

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
            echo 'builder: 1 resource will be created or updated'
        elif [[ "$plans" == "${MOCK_COUNT_IN_PLAN:-}" ]]; then
            echo 'builder: 2 resources will be created or updated'
        else
            echo 'builder: 0 resources will be created or updated'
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
  like $output, qr/should\sshow\sthat\s0\sresources/xsm, 'says why';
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

done_testing;
