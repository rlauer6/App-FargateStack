#!/usr/bin/env perl

use strict;
use warnings;

use App::S3Api;
use App::FargateStack::Builder;
use App::FargateStack::Builder::S3Bucket;
use English qw(-no_match_vars);
use Test::More;

{
  package Local::Builder;

  use Role::Tiny::With;
  with 'App::FargateStack::Builder';
  with 'App::FargateStack::Builder::S3Bucket';

  sub new {
    my ($class) = @_;

    return bless {
      config   => { bucket => { name => 'example-bucket' } },
      dryrun   => 1,
      required => [],
      existing => [],
    }, $class;
  }

  sub get_config { return shift->{config}; }
  sub get_dryrun { return shift->{dryrun}; }
  sub get_global_options { return { profile => 'sandbox', region => 'us-east-1' }; }
  sub get_logger { return shift; }
  sub info { return; }
  sub benchmark { return; }

  sub common_args {
    my ($self) = @_;

    return ( $self->get_config, $self->get_dryrun, {} );
  }

  sub inc_required_resources {
    my ( $self, @args ) = @_;

    push @{ $self->{required} }, \@args;

    return;
  }

  sub inc_existing_resources {
    my ( $self, @args ) = @_;

    push @{ $self->{existing} }, \@args;

    return;
  }
}

my ( @calls, @clients, @credentials );
my $listing = { objects => [], key_count => 0 };
my $error;

{
  no warnings qw(redefine once);

  local *Amazon::Credentials::new = sub {
    my ( $class, %args ) = @_;

    push @credentials, \%args;

    return bless {}, $class;
  };

  local *Amazon::S3::Lite::new = sub {
    my ( $class, %args ) = @_;

    push @clients, \%args;

    return bless {}, $class;
  };

  local *Amazon::S3::Lite::list_objects_v2 = sub {
    my ( $self, $bucket, %args ) = @_;

    push @calls, [ list_objects_v2 => $bucket, \%args ];

    die $error
      if $error;

    return $listing;
  };

  local *Amazon::S3::Lite::create_bucket = sub {
    my ( $self, $bucket, %args ) = @_;

    push @calls, [ create_bucket => $bucket, \%args ];

    die $error
      if $error;

    return 1;
  };

  local *App::S3Api::execute = sub { die 'unexpected AWS CLI invocation'; };

  my $s3 = App::S3Api->new( profile => 'sandbox', region => 'us-east-1', name => 'example-bucket' );

  subtest 'native discovery and creation' => sub {
    ok $s3->bucket_exists, 'empty bucket exists';
    is_deeply $calls[-1], [ list_objects_v2 => 'example-bucket', { max_keys => 1 } ], 'bounded listing';
    is_deeply $credentials[-1], { profile => 'sandbox', region => 'us-east-1' }, 'credential context';
    is $clients[-1]->{region}, 'us-east-1', 'client region';
    isa_ok $clients[-1]->{credentials}, 'Amazon::Credentials';

    $listing = undef;
    ok !$s3->bucket_exists, 'missing bucket';
    ok $s3->create_bucket, 'create configured bucket';
    is_deeply $calls[-1], [ create_bucket => 'example-bucket', { region => 'us-east-1' } ], 'default region';
    is scalar @clients, 1, 'client reused';

    $s3->set_region('us-west-2');
    ok $s3->create_bucket('another-bucket'), 'explicit name and region';
    is_deeply $calls[-1], [ create_bucket => 'another-bucket', { region => 'us-west-2' } ], 'regional creation';
    is $clients[-1]->{region}, 'us-west-2', 'new client for changed region';

    $s3->set_no_profile(1);
    $s3->bucket_exists;
    ok !exists $credentials[-1]->{profile}, 'no-profile omits configured profile';
  };

  subtest 'bucket lifecycle' => sub {
    my $builder = Local::Builder->new;

    @calls = ();
    $listing = undef;

    ok $builder->build_bucket, 'plan missing bucket';
    is_deeply $builder->{required}, [[ bucket => 'example-bucket' ]], 'plan bucket creation';
    is scalar @calls, 1, 'plan performs discovery only';

    $builder->{dryrun} = 0;
    @calls = ();

    ok $builder->build_bucket, 'apply missing bucket';
    is_deeply [ map { $_->[0] } @calls ], [qw(list_objects_v2 create_bucket)], 'create without bucket policy calls';

    $listing = { objects => [], key_count => 0 };
    @calls = ();

    ok $builder->build_bucket, 'existing bucket reused';
    is_deeply $builder->{existing}, [[ bucket => 'example-bucket' ]], 'existing resource counted';
    is scalar @calls, 1, 'no creation or policy calls';

    $error = "HTTP 403 AccessDenied\n";
    @calls = ();

    my $ok = eval { $builder->build_bucket; 1 };
    ok !$ok, 'access denied stops provisioning';
    like $EVAL_ERROR, qr/AccessDenied/sm, 'authorization failure retained';
    is scalar @calls, 1, 'no creation after denied discovery';

    $error = "HTTP 409 BucketAlreadyExists\n";
    my $created = eval { $s3->create_bucket; 1 };

    ok !$created, 'creation failure propagates';
    like $EVAL_ERROR, qr/BucketAlreadyExists/sm, 'creation diagnostic retained';

    $error = undef;
  };

  subtest 'bucket object permissions' => sub {
    my $builder = Local::Builder->new;
    my $bucket  = $builder->get_config->{bucket};
    my $arn     = 'arn:aws:s3:::example-bucket';
    my $list    = { Effect => 'Allow', Action => 's3:ListBucket', Resource => $arn };
    my $read    = ['s3:GetObject'];
    my $write   = [ @{$read}, 's3:PutObject' ];

    is_deeply $builder->add_bucket_policy, [
      { Effect => 'Allow', Action => $write, Resource => ["$arn/*"] },
      $list,
    ], 'omitted paths grant access to all objects in named bucket';
    ok !exists $bucket->{paths}, 'default does not change configuration';

    $bucket->{readonly} = 1;
    is_deeply $builder->add_bucket_policy, [
      { Effect => 'Allow', Action => $read, Resource => ["$arn/*"] },
      $list,
    ], 'readonly applies to all objects by default';

    $bucket->{paths} = [qw(images/* reports/*)];
    is_deeply $builder->add_bucket_policy, [
      { Effect => 'Allow', Action => $read, Resource => ["$arn/images/*", "$arn/reports/*"] },
      $list,
    ], 'restricted readonly access with bucket-wide listing';

    $bucket->{readonly} = 0;
    is_deeply $builder->add_bucket_policy, [
      { Effect => 'Allow', Action => $write, Resource => ["$arn/images/*", "$arn/reports/*"] },
      $list,
    ], 'restricted read/write access with bucket-wide listing';

    $bucket->{paths} = ['*'];
    is_deeply $builder->add_bucket_policy, [
      { Effect => 'Allow', Action => $write, Resource => ["$arn/*"] },
      $list,
    ], 'explicit wildcard remains supported';

    $bucket->{paths} = [];
    is_deeply $builder->add_bucket_policy, [$list], 'empty paths grant listing only';

    foreach my $paths ( undef, '*', {}, [''], [undef], [{}] ) {
      $bucket->{paths} = $paths;
      eval { $builder->add_bucket_policy; };
      like $EVAL_ERROR, qr/bucket[.]paths/sm, 'malformed paths rejected';
    }
  };

  subtest 'obsolete configuration' => sub {
    my $builder = Local::Builder->new;

    $builder->get_config->{bucket}->{policy} = 'old-policy.json';
    @calls = ();

    my $ok = eval { $builder->build; 1 };
    ok !$ok, 'explicit bucket policy rejected';
    like $EVAL_ERROR, qr/bucket[.]policy is no longer supported/sm, 'migration diagnostic';
    is scalar @calls, 0, 'no S3 requests';
    ok !$s3->can('put_bucket_policy'), 'bucket policy writer removed';
    ok !$s3->can('policy_exists'), 'bucket policy reader removed';
  };
}

done_testing;

1;
