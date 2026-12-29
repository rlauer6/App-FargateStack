#!/usr/bin/env perl

use strict;
use warnings;

use App::FargateStack::Init;
use File::Temp qw(tempdir);
use Test::More;

our @log;

{

  package Local::Route53;

  sub new { my ( $class, %options ) = @_; return bless {%options}, $class; }

  package Local::Stack;

  use Role::Tiny::With;

  with 'App::FargateStack::Init';

  our $AUTOLOAD;

  sub new { my ( $class, %options ) = @_; return bless { region => 'us-east-1', %options }, $class; }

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

  sub command { return 'plan'; }

  sub log_warn  { my ( $self, $format, @args ) = @_; push @main::log, sprintf $format, @args; return; }
  sub log_debug { return; }
  sub log_trace { return; }

  sub fetch_route53 { my ( $self, %options ) = @_; $self->{route53} = \%options; return; }
}

my $empty = tempdir( CLEANUP => 1 );
my %home  = ( empty => $empty );

foreach my $name (qw(config credentials other)) {
  $home{$name} = tempdir( CLEANUP => 1 );
  mkdir "$home{$name}/.aws" or die "could not create .aws\n";

  my $file = $name eq 'credentials' ? 'credentials' : 'config';
  open my $fh, '>', "$home{$name}/.aws/$file" or die "could not write $file\n";
  print {$fh} $name eq 'other' ? "[profile sandbox]\n# [default]\n" : "[profile sandbox]\n[default]\nregion = us-east-1\n";
  close $fh or die "could not write $file\n";
}

my %keys = ( AWS_ACCESS_KEY_ID => 'id', AWS_SECRET_ACCESS_KEY => 'secret' );

########################################################################
sub select_credentials {
########################################################################
  my (%args) = @_;

  local %ENV = ( %ENV, HOME => $home{ $args{home} // 'config' } );
  delete @ENV{qw(AWS_PROFILE AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN)};
  %ENV = ( %ENV, %{ $args{env} // {} } );

  @log = ();

  my $config = { %{ $args{config} // {} } };
  my $stack  = Local::Stack->new( config => $config, %{ $args{options} // {} } );

  $stack->_init_defaults($config);
  $stack->_init_route53;

  return $stack;
}

my @tests = (
  # name, arguments, profile, source, in the configuration file, warning
  [ '--profile', { options => { profile => 'cli' }, config => { profile => 'yml' }, env => \%keys },
    'cli', 'command line', 'cli'
  ],
  [ 'configuration file',     { config => { profile => 'yml' }, env => \%keys }, 'yml', 'config',                  'yml' ],
  [ 'AWS_PROFILE',            { env    => { %keys, AWS_PROFILE => 'env' } },     'env', 'environment',             'env' ],
  [ 'keys',                   { env    => \%keys },                              undef, 'environment credentials', undef ],
  [ 'keys, no ~/.aws',        { env    => \%keys, home => 'empty' },             undef, 'environment credentials', undef ],
  [ 'default in config',      {}, 'default', 'default', 'default', qr/no\sprofile\swas\sselected/xsm ],
  [ 'default in credentials', { home => 'credentials' }, 'default', 'default', 'default', qr/no\sprofile\swas\sselected/xsm ],
  [ 'only an access key ID',  { env  => { AWS_ACCESS_KEY_ID => 'id' } }, 'default', 'default', 'default', qr/no\sprofile/xsm ],
  [ 'other profiles only',    { home => 'other' },                       undef,     'container or instance role', undef ],
  [ 'nothing at all',         { home => 'empty' },                       undef,     'container or instance role', undef ],
  [ 'configuration file, no ~/.aws', { config => { profile => 'yml' }, env => \%keys, home => 'empty' },
    undef, 'environment credentials, no profiles here',
    'yml', qr/\[yml\]\sis\snot\savailable\shere/xsm
  ],
  [ 'configuration file, not in ~/.aws',
    { config => { profile => 'yml' }, env => \%keys, home => 'other' },
    'yml', 'config', 'yml'
  ],
  [ 'configuration file, no ~/.aws, no keys', { config  => { profile    => 'yml' }, home => 'empty' }, 'yml', 'config', 'yml' ],
  [ '--no-profile',                           { options => { no_profile => 1 }, env => \%keys }, undef, '--no-profile', undef ],
  [ '--no-profile, profile in file',
    { options => { no_profile => 1 }, config => { profile => 'yml' }, env => \%keys },
    undef, '--no-profile', 'yml'
  ],
  [ '--no-profile, profile in history',
    { options => { no_profile => 1, profile => 'history' }, env => \%keys },
    undef, '--no-profile', undef
  ],
);

foreach my $test (@tests) {
  my ( $name, $args, $profile, $source, $recorded, $warning ) = @{$test};

  subtest $name => sub {
    my $stack = select_credentials( %{$args} );

    is $stack->get_profile,        $profile, 'profile';
    is $stack->get_profile_source, $source,  'source';

    # what the AWS clients are given
    my $options = $stack->get_global_options;
    is $options->{profile},            $profile,                 'client profile';
    is $options->{no_profile} ? 1 : 0, defined $profile ? 0 : 1, 'client only looks at profiles if there is one';

    is $stack->get_config->{profile}, $recorded, 'configuration file';
    is exists $stack->get_config->{profile}            ? 1 : 0, defined $recorded ? 1 : 0, 'no empty profile';
    is exists $stack->get_config->{route53}->{profile} ? 1 : 0, defined $profile  ? 1 : 0, 'no empty DNS profile';

    if ($warning) {
      like "@log", $warning, 'warning';
    }
    else {
      is "@log", q{}, 'no warning';
    }
  };
}

subtest 'DNS profile' => sub {
  my $config = { route53 => { profile => 'dns' } };

  my $stack = select_credentials( env => \%keys, config => $config );
  is $stack->{route53}->{profile},    'dns', 'named in the configuration file';
  is $stack->{route53}->{no_profile}, 0,     'used with credentials from the environment';
  is $stack->get_no_profile,          1,     'the other clients use the environment';

  $stack = select_credentials( env => \%keys, options => { route53_profile => 'dns' } );
  is $stack->{route53}->{no_profile}, 0, 'named on the command line';

  $stack = select_credentials( env => \%keys );
  is $stack->{route53}->{no_profile}, 1, 'not named';

  $stack = select_credentials( env => \%keys, config => $config, options => { no_profile => 1 } );
  is $stack->{route53}->{no_profile}, 1, '--no-profile ignores it';

  $stack = select_credentials( config => { profile => 'yml', %{$config} } );
  is $stack->{route53}->{no_profile}, 0,     'with a profile';
  is $stack->{route53}->{profile},    'dns', 'as before';
};

subtest 'DNS profile, no ~/.aws' => sub {
  my %args = ( env => \%keys, home => 'empty' );

  my $stack = select_credentials( %args, config => { profile => 'yml', route53 => { profile => 'yml' } } );
  is $stack->{route53}->{no_profile}, 1, 'same profile, same credentials';

  $stack = select_credentials( %args, config => { profile => 'yml', route53 => { profile => 'dns' } } );
  is $stack->{route53}->{no_profile}, 0, 'another account, do not use these credentials';
};

done_testing;

1;
