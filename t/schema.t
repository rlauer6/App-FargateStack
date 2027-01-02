#!/usr/bin/env perl

# An older version must not use a file that it does not understand

use strict;
use warnings;

use App::FargateStack;
use App::FargateStack::Schema qw(check_schema raise_schema stamp_config);
use English qw(-no_match_vars);
use File::Temp qw(tempdir);
use Test::More;
use YAML qw(LoadFile);

my $VERSION = $App::FargateStack::Schema::VERSION;
my $SCHEMA  = $App::FargateStack::Schema::SCHEMA;
my $NEWER   = $SCHEMA + 1;

my $file = tempdir( CLEANUP => 1 ) . '/stack.yml';

{

  package Local::Stack;

  use parent -norequire, qw(App::FargateStack);

  sub new             { my ( $class, %options ) = @_; return bless {%options}, $class; }
  sub get_config      { return shift->{config}; }
  sub set_config      { my ( $self, $config ) = @_; return $self->{config} = $config; }
  sub get_config_name { return $file; }
  sub get_update      { return 1; }
  sub log_warn        { return; }
  sub log_info        { return; }
}

########################################################################
sub write_file {
########################################################################
  my ($text) = @_;

  open my $fh, '>', $file or die $OS_ERROR;
  print {$fh} "app:\n  name: demo\n$text";
  close $fh or die $OS_ERROR;

  return;
}

subtest 'load' => sub {
  foreach my $text ( q{}, "schema: 1\n", "schema: $SCHEMA\nupdated_by: 9.9.9\n" ) {
    write_file($text);
    ok eval { Local::Stack->new->_init_config; }, 'accepted' or diag $EVAL_ERROR;
  }

  write_file("schema: $NEWER\nupdated_by: 9.9.9\n");
  ok !eval { Local::Stack->new->_init_config; return 1; }, 'newer file';
  like $EVAL_ERROR, qr/saved\sby\sApp::FargateStack\s9[.]9[.]9,\sand\sthis\sis\s\Q$VERSION\E[.]\n/xsm, 'says who saved it';
  like $EVAL_ERROR, qr/Use\sthe\snewer\sversion[.]\n\z/xsm,                                            'and what to do';

  write_file("schema: 10\n");
  ok !eval { Local::Stack->new->_init_config; return 1; }, 'compared as a number';
  like $EVAL_ERROR, qr/saved\sby\sa\snewer\sversion/xsm, 'without updated_by';

  foreach my $schema ( qw(abc 0 1.5 -1), q{} ) {
    write_file("schema: $schema\n");
    ok !eval { Local::Stack->new->_init_config; return 1; }, "[$schema]";
    like $EVAL_ERROR, qr/is\snot\svalid/xsm, 'not valid';
  }
};

subtest 'save' => sub {
  write_file(q{});

  my $stack = Local::Stack->new;
  $stack->_init_config;
  $stack->update_config;

  my $saved = LoadFile($file);
  is $saved->{schema},     1,        'a file without it is 1';
  is $saved->{updated_by}, $VERSION, 'version';

  my $id = $saved->{id};
  @{$saved}{qw(updated_by domain)} = ( '9.9.9', 'app.example.com' );
  YAML::DumpFile( $file, $saved );

  $stack = Local::Stack->new;
  $stack->_init_config;
  $stack->{config}->{domain} = 'www.example.com';
  $stack->update_config;
  $saved = LoadFile($file);
  is $saved->{updated_by}, $VERSION, 'version is replaced';
  isnt $saved->{id},       undef,    'id';

  $stack->update_config;
  is LoadFile($file)->{id}, $saved->{id}, 'id does not depend on the version or the time';

  is stamp_config( { schema => 7 } )->{schema}, 7, 'saving does not change a schema';
  is stamp_config( raise_schema( {} ) )->{schema}, $SCHEMA, 'after apply has raised it';
};

done_testing;
