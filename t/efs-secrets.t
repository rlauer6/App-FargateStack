#!/usr/bin/env perl

use strict;
use warnings;

use App::EFS;
use App::SecretsManager;
use App::FargateStack::Builder::EFS;
use App::FargateStack::Builder::Secrets;
use English qw(-no_match_vars);
use JSON;
use Test::More;

my $fs_id = 'fs-example';
my $fs_arn = "arn:aws:elasticfilesystem:us-east-1:123456789012:file-system/$fs_id";
my $secret_name = '/example/password';
my $secret_arn = "arn:aws:secretsmanager:us-east-1:123456789012:secret:$secret_name-abcdef";

my $systems = { FileSystems => [ { FileSystemId => $fs_id, FileSystemArn => $fs_arn } ] };
my $targets = { MountTargets => [ { NetworkInterfaceId => 'eni-test' } ] };
my $secrets = {
  SecretList => [
    { Name => "$secret_name-other", ARN => "$secret_arn-other" },
    { Name => $secret_name, ARN => $secret_arn },
  ],
};

my ( @calls, @clients, @credentials );
my %response = (
  DescribeFileSystems  => $systems,
  DescribeMountTargets => $targets,
  ListSecrets          => $secrets,
);

########################################################################
sub respond {
########################################################################
  my ( $operation, $parameters ) = @_;

  push @calls, [ $operation, $parameters ];

  my $result = $response{$operation};

  die $result
    if !ref $result;

  return $result;
}

{
  package Local::Builder;

  sub new {
    my ( $class, $efs, $secrets ) = @_;

    return bless { efs => $efs, secrets_manager => $secrets, cache => 0 }, $class;
  }

  sub fetch_efs { return shift->{efs}; }
  sub fetch_secrets { return shift->{secrets_manager}; }
  sub get_cache { return shift->{cache}; }
  sub set_secrets { my ( $self, $value ) = @_; $self->{secrets} = $value; return; }
  sub log_info { return; }
  sub log_error { return; }
}

{
  no warnings qw(redefine once);

  local *Amazon::Credentials::new = sub {
    my ( $class, %options ) = @_;

    push @credentials, \%options;

    return bless {}, $class;
  };

  local *Amazon::API::EFS::new = sub {
    my ( $class, %options ) = @_;

    push @clients, [ $class, \%options ];

    return bless {}, $class;
  };

  local *Amazon::API::SecretsManager::new = sub {
    my ( $class, %options ) = @_;

    push @clients, [ $class, \%options ];

    return bless {}, $class;
  };

  local *Amazon::API::EFS::DescribeFileSystems = sub { return respond( 'DescribeFileSystems', $_[1] ); };
  local *Amazon::API::EFS::DescribeMountTargets = sub { return respond( 'DescribeMountTargets', $_[1] ); };
  local *Amazon::API::SecretsManager::ListSecrets = sub { return respond( 'ListSecrets', $_[1] ); };
  local *App::EFS::execute = sub { die 'unexpected AWS CLI invocation'; };
  local *App::SecretsManager::execute = sub { die 'unexpected AWS CLI invocation'; };

  local *App::FargateStack::Builder::EFS::log_die = sub {
    my ( $self, $format, @args ) = @_;

    die sprintf $format, @args;
  };

  local *App::FargateStack::Builder::Secrets::log_die = sub {
    my ( $self, $format, @args ) = @_;

    die sprintf $format, @args;
  };

  my $efs = App::EFS->new( profile => 'sandbox', region => 'us-east-1' );
  my $sm = App::SecretsManager->new( profile => 'sandbox', region => 'us-east-1' );
  my $builder = Local::Builder->new( $efs, $sm );

  subtest 'native EFS discovery' => sub {
    is_deeply $efs->describe_file_systems, $systems, 'full file systems response';
    is_deeply $calls[-1], [ DescribeFileSystems => {} ], 'unfiltered request';
    is_deeply $credentials[-1], { profile => 'sandbox', region => 'us-east-1' }, 'credential context';
    is $clients[-1]->[1]->{use_paginator}, 1, 'automatic pagination';

    is_deeply $efs->describe_file_systems( $fs_id, 'FileSystems' ), $systems->{FileSystems}, 'select file systems';
    is_deeply $calls[-1], [ DescribeFileSystems => { FileSystemId => $fs_id } ], 'native ID parameter';

    is_deeply $efs->describe_mount_targets( $fs_id, 'MountTargets' ), $targets->{MountTargets}, 'mount targets';
    is_deeply $calls[-1], [ DescribeMountTargets => { FileSystemId => $fs_id } ], 'native mount targets request';
    is scalar @clients, 1, 'client reused';

    $response{DescribeMountTargets} = "simulated mount target failure\n";
    ok !defined $efs->describe_mount_targets($fs_id), 'API failure';
    like $efs->get_error, qr/simulated mount target failure/sm, 'underlying error retained';
    is $efs->get_last_result, q{}, 'stale response cleared';

    $response{DescribeMountTargets} = { MountTargets => [] };
    is_deeply $efs->describe_mount_targets( $fs_id, 'MountTargets' ), [], 'empty targets';
    ok $efs->check_result, 'empty response is not an error';
    $response{DescribeMountTargets} = $targets;
  };

  subtest 'EFS volume configuration' => sub {
    my $task = { efs => { id => $fs_id, path => '/data', mount_point => '/mnt/example', readonly => 1 } };
    my ( $volumes, $mounts ) = App::FargateStack::Builder::EFS::add_volumes( $builder, $task );

    is $task->{efs}->{arn}, $fs_arn, 'resolved ARN stored';
    is_deeply $volumes, [
      { name => 'efs-volume', efsVolumeConfiguration => {
          fileSystemId => $fs_id, rootDirectory => '/data', transitEncryption => 'ENABLED',
        },
      },
    ], 'volume configuration';
    is_deeply $mounts, [
      { sourceVolume => 'efs-volume', containerPath => '/mnt/example', readOnly => JSON::true },
    ], 'mount configuration';

    $response{DescribeFileSystems} = { FileSystems => [] };
    eval { App::FargateStack::Builder::EFS::add_volumes( $builder, $task ); };
    like $EVAL_ERROR, qr/no such EFS file system/sm, 'empty result cannot become a volume';

    $response{DescribeFileSystems} = { FileSystems => [ { FileSystemId => $fs_id } ] };
    eval { App::FargateStack::Builder::EFS::add_volumes( $builder, $task ); };
    like $EVAL_ERROR, qr/no ARN returned/sm, 'missing ARN rejected';

    $response{DescribeFileSystems} = "simulated EFS permission failure\n";
    eval { App::FargateStack::Builder::EFS::add_volumes( $builder, $task ); };
    like $EVAL_ERROR, qr/simulated EFS permission failure/sm, 'API error propagated';
    $response{DescribeFileSystems} = $systems;
  };

  subtest 'native secret lookup' => sub {
    is $sm->find_secret_arn($secret_name), $secret_arn, 'exact rather than prefix match';
    is_deeply $calls[-1], [
      ListSecrets => { Filters => [ { Key => 'name', Values => [$secret_name] } ] },
    ], 'native name filter';
    is $clients[-1]->[0], 'Amazon::API::SecretsManager', 'native client';
    is $clients[-1]->[1]->{use_paginator}, 1, 'automatic pagination';
    is decode_json( $sm->get_last_result ), $secret_arn, 'selected ARN retained';

    $response{ListSecrets} = { SecretList => [ $secrets->{SecretList}->[0] ] };
    ok !defined $sm->find_secret_arn($secret_name), 'prefix-only match rejected';
    ok $sm->check_result, 'absence is not an API error';
    is $sm->get_last_result, 'null', 'no selected ARN';

    $response{ListSecrets} = "simulated Secrets Manager permission failure\n";
    ok !defined $sm->find_secret_arn($secret_name), 'API error';
    like $sm->get_error, qr/simulated Secrets Manager permission failure/sm, 'underlying error retained';
    is $sm->get_last_result, q{}, 'stale response cleared';

    $response{ListSecrets} = $secrets;
    is $sm->find_secret_arn($secret_name), $secret_arn, 'success after error';
    ok $sm->check_result, 'error cleared';
    is scalar @clients, 2, 'Secrets Manager client reused';
  };

  subtest 'secret injection' => sub {
    my $task = { secrets => ["$secret_name:DB_PASSWORD"] };
    my $definition = [{ name => 'DB_PASSWORD', valueFrom => $secret_arn }];

    is_deeply App::FargateStack::Builder::Secrets::add_secrets( $builder, $task ),
      $definition, 'only ARN placed in task definition';
    is_deeply $builder->{secrets}, $definition, 'resolved secrets retained for policy';

    $response{ListSecrets} = { SecretList => [] };
    eval { App::FargateStack::Builder::Secrets::add_secrets( $builder, $task ); };
    like $EVAL_ERROR, qr/Secret not found/sm, 'missing secret rejected';

    $response{ListSecrets} = "simulated Secrets Manager permission failure\n";
    eval { App::FargateStack::Builder::Secrets::add_secrets( $builder, $task ); };
    like $EVAL_ERROR, qr/simulated Secrets Manager permission failure/sm, 'API failure propagated';

    my $before = scalar @calls;
    $builder->{cache} = 1;
    $task->{secrets} = [{ "$secret_name:DB_PASSWORD" => $secret_arn }];
    is_deeply App::FargateStack::Builder::Secrets::add_secrets( $builder, $task ), $definition, 'cached ARN retained';
    is scalar @calls, $before, 'cached secret does not call AWS';
  };
}

done_testing;

1;
