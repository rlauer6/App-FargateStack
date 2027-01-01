#!/usr/bin/env perl

# Which region is used, and where it comes from. Nobody should find out
# from a bill that a stack is in a region that they did not select.

use strict;
use warnings;

use App::FargateStack::Init;
use English qw(-no_match_vars);
use File::Temp qw(tempdir);
use Test::More;

our @log;

{

  package Local::Stack;

  use Role::Tiny::With;

  with 'App::FargateStack::Init';

  our $AUTOLOAD;

  sub new { my ( $class, %options ) = @_; return bless {%options}, $class; }

  # accessors
  sub AUTOLOAD {
    my ( $self, @args ) = @_;

    my ( $action, $name ) = $AUTOLOAD =~ /::(get|set)_(\w+)\z/xsm;

    return
      if $AUTOLOAD =~ /::DESTROY\z/xsm;

    die "unexpected method $AUTOLOAD\n"
      if !$action;

    return $action eq 'set' ? $self->{$name} = $args[0] : $self->{$name};
  }

  sub log_warn { my ( $self, $format, @args ) = @_; push @main::log, sprintf $format, @args; return; }
}

my $home = tempdir( CLEANUP => 1 );
mkdir "$home/.aws" or die "could not create .aws: $OS_ERROR\n";

my %files = (
  config => "[default]\nregion = eu-west-1\n[profile west]\nregion=us-west-2\n[profile none]\noutput = json\n"
    . "[profile sso]\nsso_region = eu-north-1\n[profile both]\nregion = us-west-1\n",
  credentials => "[both]\nregion = ca-central-1\n[plain]\nregion = sa-east-1\n",
);

foreach my $name ( keys %files ) {
  open my $fh, '>', "$home/.aws/$name" or die "could not write $name: $OS_ERROR\n";
  print {$fh} $files{$name};
  close $fh or die "could not write $name: $OS_ERROR\n";
}

########################################################################
sub init_stack {
########################################################################
  my (%args) = @_;

  local %ENV = ( %ENV, HOME => $home );
  delete @ENV{qw(AWS_PROFILE AWS_REGION AWS_DEFAULT_REGION AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN)};
  %ENV = ( %ENV, %{ $args{env} // {} } );

  @log = ();

  my $config = { config_name => 'my-stack.yml', %{ $args{config} // {} } };
  my $stack  = Local::Stack->new( config => $config, profile => 'none', %{ $args{options} // {} } );

  $stack->_init_defaults($config);

  return $stack;
}

my %keys = ( AWS_ACCESS_KEY_ID => 'id',        AWS_SECRET_ACCESS_KEY => 'secret' );
my %both = ( AWS_REGION        => 'us-west-1', AWS_DEFAULT_REGION    => 'us-east-2' );

my @tests = (
  # name, region, arguments
  [ 'configuration file',
    'eu-west-1', { config => { region => 'eu-west-1' }, env => \%both, options => { profile => 'west' } }
  ],
  [ 'same --region',      'eu-west-1',  { config => { region => 'eu-west-1' }, options => { region => 'eu-west-1' } } ],
  [ '--region',           'ap-south-1', { options => { region => 'ap-south-1', profile => 'west' }, env => \%both } ],
  [ 'AWS_REGION',         'us-west-1',  { env => \%both, options => { profile => 'west' } } ],
  [ 'AWS_DEFAULT_REGION', 'us-east-2',  { env => { AWS_DEFAULT_REGION => 'us-east-2' }, options => { profile => 'west' } } ],
  [ 'empty AWS_REGION',       'us-east-2',    { env     => { %both, AWS_REGION => q{} } } ],
  [ '--profile',              'us-west-2',    { options => { profile           => 'west' } } ],
  [ 'AWS_PROFILE',            'us-west-2',    { options => { profile           => undef }, env => { AWS_PROFILE => 'west' } } ],
  [ 'default profile',        'eu-west-1',    { options => { profile           => undef } } ],
  [ 'profile in credentials', 'sa-east-1',    { options => { profile           => 'plain' } } ],
  [ 'profile in both files',  'ca-central-1', { options => { profile           => 'both' } } ],
  [ 'profile without a region', 'us-east-1',  {}, 1 ],
  [ 'SSO region is not used',   'us-east-1',  { options => { profile => 'sso' } },                1 ],
  [ 'unknown profile',          'us-east-1',  { options => { profile => 'missing' } },            1 ],
  [ 'keys, no profile',         'us-east-1',  { options => { profile => undef }, env => \%keys }, 1 ],
);

foreach my $test (@tests) {
  my ( $name, $region, $args, $is_default ) = @{$test};

  subtest $name => sub {
    my $stack = init_stack( %{$args} );

    is $stack->get_region,                   $region, 'region';
    is $stack->get_config->{region},         $region, 'recorded in the configuration';
    is $stack->get_global_options->{region}, $region, 'used by the AWS clients';

    my @warnings = grep {/no\sregion\swas\sselected/xsm} @log;
    is scalar @warnings, $is_default ? 1 : 0, $is_default ? 'warning' : 'no warning';
  };
}

subtest 'a different --region' => sub {
  my %args = ( config => { region => 'eu-west-1' }, options => { region => 'us-west-2' } );

  ok !eval { init_stack(%args); return 1; }, 'stops';
  like $EVAL_ERROR, qr/--region\s\[us-west-2\]\sdoes\snot\smatch\sthe\sregion\s\[eu-west-1\]\sin\s\[my-stack[.]yml\]/xsm,
    'says why';
  like $EVAL_ERROR, qr/create\sa\snew\sstack/xsm, 'says what to do';
};

done_testing;
