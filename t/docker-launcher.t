#!/usr/bin/env perl

use strict;
use warnings;

use English qw(-no_match_vars);
use File::Copy qw(copy);
use File::Temp qw(tempdir);
use IPC::Open3 qw(open3);
use Symbol qw(gensym);
use Test::More;

my $launcher = -f 'bin/app-FargateStack-docker' ? 'bin/app-FargateStack-docker' : 'bin/app-FargateStack-docker.in';
my $checker = -f 'bin/app-FargateStack-checker-docker' ? 'bin/app-FargateStack-checker-docker' : 'bin/app-FargateStack-checker-docker.in';

plan skip_all => 'Docker launcher sources unavailable'
  if !-f $launcher || !-f $checker;

my ($bash) = grep { -x $_ } map { "$_/bash" } split /:/xsm, $ENV{PATH};
plan skip_all => 'Bash unavailable'
  if !$bash;

my $dir = tempdir( CLEANUP => 1 );

foreach my $pair ( [ $launcher, 'app-FargateStack-docker' ], [ $checker, 'app-FargateStack-checker-docker' ] ) {
  my ( $source, $name ) = @{$pair};

  copy $source, "$dir/$name" or die $OS_ERROR;
  chmod oct '0700', "$dir/$name" or die $OS_ERROR;
}

########################################################################
sub mock_command {
########################################################################
  my ( $name, $script ) = @_;

  open my $fh, '>', "$dir/$name" or die $OS_ERROR;
  print {$fh} "#!/bin/sh\n$script\n";
  close $fh or die $OS_ERROR;
  chmod oct '0700', "$dir/$name" or die $OS_ERROR;

  return;
}

mock_command( docker => <<'MOCK' );
printf '%s\n' "$@"
exit "${MOCK_DOCKER_EXIT:-0}"
MOCK

mock_command( stat => <<'MOCK' );
[ "$*" = '-c %g /var/run/docker.sock' ] || exit 1
printf '1234\n'
MOCK

########################################################################
sub invoke {
########################################################################
  my ( $name, @args ) = @_;

  my $stderr = gensym;
  my $pid = open3( my $stdin, my $stdout, $stderr, $bash, "$dir/$name", @args );

  close $stdin or die $OS_ERROR;
  my @output = <$stdout>;
  chomp @output;
  my $error = do { local $INPUT_RECORD_SEPARATOR; <$stderr>; };
  close $stdout;
  close $stderr;
  waitpid $pid, 0;

  return ( $CHILD_ERROR >> 8, \@output, $error // q{} );
}

local $ENV{PATH} = "$dir:$ENV{PATH}";
local $ENV{AFS_DOCKER} = 0;
local $ENV{AFS_IMAGE} = 'test/afs:v1';
local $ENV{MOCK_DOCKER_EXIT} = 0;
local $ENV{AWS_ACCESS_KEY_ID} = 'test-key-id';
local $ENV{AWS_SECRET_ACCESS_KEY} = 'test-secret';
local $ENV{AWS_SESSION_TOKEN} = 'test-token';

subtest 'default invocation' => sub {
  my ( $status, $args, $error ) = invoke( 'app-FargateStack-docker', '--region', 'us-east-1', 'plan' );

  is $status, 0, 'success';
  is $error, q{}, 'no diagnostics';
  is_deeply [ @{$args}[-5 .. -1] ], [ qw(test/afs:v1 --no-profile --region us-east-1 plan) ], 'preserve CLI arguments';
  my $options = join "\n", @{$args};
  like $options, qr/--env\nAWS_ACCESS_KEY_ID\n--env\nAWS_SECRET_ACCESS_KEY\n--env\nAWS_SESSION_TOKEN/xsm, 'forward credential names';
  unlike $options, qr/test-key-id|test-secret|test-token|AWS_PROFILE|[.]aws|docker[.]sock|--tty/xsm, 'no secret values, profile mounts, socket or TTY';
  like $options, qr/--workdir\n\/work/xsm, 'working directory';

  ( $status, $args ) = invoke('app-FargateStack-docker');
  is_deeply [ @{$args}[-2 .. -1] ], [qw(--no-profile help)], 'default help';

  local $ENV{MOCK_DOCKER_EXIT} = 7;
  ( $status, $args ) = invoke( 'app-FargateStack-docker', 'run-task' );
  is $status, 7, 'exit status preserved';
};

subtest 'explicit Docker access' => sub {
  local $ENV{AFS_DOCKER} = 1;
  my ( $status, $args, $error ) = invoke( 'app-FargateStack-docker', 'deploy-image', 'web:v1' );

  is $status, 0, 'success';
  is $error, q{}, 'no diagnostics';
  my $options = join "\n", @{$args};
  like $options, qr/--env\nAFS_DOCKER=1/xsm, 'opt-in forwarded';
  like $options, qr/--mount\ntype=bind,source=\/var\/run\/docker[.]sock,target=\/var\/run\/docker[.]sock/xsm, 'socket mounted';
  like $options, qr/--group-add\n1234/xsm, 'socket group added';

  ( $status, $args ) = invoke( 'app-FargateStack-checker-docker', '--no-secrets', 'ExampleRole' );
  is $status, 0, 'legacy checker succeeds';
  is_deeply [ @{$args}[-4 .. -1] ], [qw(--no-profile check-permissions --no-check-secrets ExampleRole)], 'legacy arguments translated';
  unlike join( "\n", @{$args} ), qr/docker[.]sock|AFS_DOCKER=1|[.]aws/xsm, 'checker does not get Docker or profile files';
};

subtest 'Docker is missing' => sub {
  my $empty = tempdir( CLEANUP => 1 );
  local $ENV{PATH} = $empty;
  my ( $status, $args, $error ) = invoke( 'app-FargateStack-docker', '--version' );

  isnt $status, 0, 'failure';
  like $error, qr/Docker\sis\srequired/xsm, 'diagnostic';
};

done_testing;

1;
