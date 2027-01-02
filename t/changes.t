#!/usr/bin/env perl

# plan may only say "no changes" if apply would not change anything

use strict;
use warnings;

use App::FargateStack;
use App::FargateStack::Builder;
use App::FargateStack::Builder::Autoscaling;
use App::FargateStack::Builder::Certificate;
use CLI::Simple::Utils qw(slurp);
use English qw(-no_match_vars);
use File::Basename qw(basename);
use File::Temp qw(tempdir);
use Test::More;
use YAML qw(LoadFile);

our @log;

my $dir  = tempdir( CLEANUP => 1 );
my $file = "$dir/stack.yml";

{

  package Local::AWS;

  our $AUTOLOAD;

  sub new          { my ( $class, %values ) = @_; return bless {%values}, $class; }
  sub check_result { return 1; }

  sub AUTOLOAD {
    my ($self) = @_;
    my ($name) = $AUTOLOAD =~ /(\w+)\z/xsm;

    return
      if $name eq 'DESTROY';

    push @{ $self->{calls} }, $name;

    return $self->{$name};
  }

  package Local::Stack;

  use parent -norequire, qw(App::FargateStack);

  sub new                       { my ( $class, %options ) = @_; return bless {%options}, $class; }
  sub get                       { my ( $self, $name ) = @_; return $self->{$name}; }
  sub set                       { my ( $self, $name, $value ) = @_; return $self->{$name} = $value; }
  sub get_config                { return shift->{config}; }
  sub get_config_name           { return $file; }
  sub get_dryrun                { return shift->{dryrun}; }
  sub get_update                { return !shift->{no_update}; }
  sub get_cache                 { return q{}; }
  sub set__var_pool             { return; }
  sub get_force                 { return 1; }
  sub get_required_resources    { return shift->{required_resources}; }
  sub get_efs_sgs               { return shift->{efs_groups} // []; }
  sub find_efs_group            { return shift->{efs_group}; }
  sub is_efs_ingress_authorized { return shift->{authorized}; }
  sub fetch_acm                 { return shift->{acm}; }
  sub certificate_exists        { return shift->{certificate}; }
  sub log_debug                 { return; }
  sub log_trace                 { return; }
  sub log_info                  { my ( $self, $format, @args ) = @_; push @main::log, sprintf $format, @args; return; }
  sub log_warn                  { my ( $self, $format, @args ) = @_; push @main::log, sprintf $format, @args; return; }
}

########################################################################
# Each message about a change must be near a count. The exceptions are
# part of a change that is counted, or not a change.
########################################################################
my $NOT_COUNTED = qr{
    Beginning
  | deferring\slistener\screation
  | no\s%s\sALBs\swere\sfound
  | authorizing\singress\sfor\s\[%s\]\son\sport[(]s[)]
  | will\sdecide\swho\scan\suse
  | apply\swill\sshow\sthe\srecord
  | will\sbe\sdeleted.{0,40}?\$(?:rule|domain)    # destroy
  | replacing\sdefault\sforward                   # destroy
  | current\sstate:                               # enable and disable
  | '%s:\s%s'                                     # the last line
  | ALB\screation\sforced                         # counted once, for both messages
  | no\susable\sALB\sfound
  | task\sdefinition\sfor\s\[%s\]\shas\schanged   # counted before the message
}xsm;

subtest 'every message about a change is counted' => sub {
  my ($path) = $INC{'App/FargateStack/Builder.pm'} =~ /\A(.*)[.]pm\z/xsm;
  my $checked = 0;

  foreach my $source ( "$path.pm", sort glob "$path/*.pm" ) {
    my $code = slurp($source);

    while ( $code =~ /^sub\s(\w+)(.*?)^}/gxsm ) {
      my ( $name, $body ) = ( $1, $2 );

      next
        if $name =~ /\A_?(?:delete|teardown)/xsm;

      my @statements = split /;\n/xsm, $body;

      foreach my $i ( 0 .. $#statements ) {
        my $statement = $statements[$i];

        next
          if $statement !~ /log_(?:info|warn|error)[(].*(?:\$dryrun|get_dryrun)/xsm || $statement =~ $NOT_COUNTED;

        my ( $first, $last ) = ( $i > 3 ? $i - 3 : 0, $i + 3 > $#statements ? $#statements : $i + 3 );

        my ($message) = $statement =~ /'([^']+)'/xsm;
        ok scalar( grep {/inc_required_resources/xsm} @statements[ $first .. $last ] ),
          sprintf '%s %s: %s', basename($source), $name, $message;
        ++$checked;
      }
    }
  }

  cmp_ok $checked, '>', 30, 'found the messages';
};

subtest 'last line' => sub {
  foreach my $test (
    [ {}, 'no changes', 'no changes' ],
    [ { bucket => 'b' },                    '1 change will be made',  '1 change was made' ],
    [ { bucket => 'b', rules => [ 1, 2 ] }, '3 changes will be made', '3 changes were made' ],
  ) {
    my ( $resources, $plan, $apply ) = @{$test};

    is( Local::Stack->new( required_resources => $resources, dryrun => '(dryrun)' )->describe_changes, $plan,  $plan );
    is( Local::Stack->new( required_resources => $resources, dryrun => q{} )->describe_changes,        $apply, $apply );
  }

  my $stack = Local::Stack->new;
  $stack->inc_required_resources( rules => [ 'a', 'b' ] );
  $stack->inc_required_resources( rules => ['c'] );
  is_deeply $stack->{required_resources}, { rules => [qw(a b c)] }, 'all of a list are counted';
};

subtest 'configuration file' => sub {
  my $config = { app => { name => 'demo' }, tasks => { web => { memory => 512, alb => 'false' } } };
  my $stack  = Local::Stack->new( config => $config );

  @log = ();
  $stack->update_config;
  is_deeply \@log, ["config: saved [$file]"], 'new file';
  is LoadFile($file)->{app}->{name}, 'demo', 'content';

  # another command, with an older time, and a number that was read as text
  my $saved = LoadFile($file);
  $saved->{last_updated} = 'before';
  YAML::DumpFile( $file, $saved );
  my $text = slurp($file);

  foreach my $memory ( 512, '512' ) {
    @log = ();
    $config->{tasks}->{web}->{memory} = $memory;
    $stack->update_config;
    is_deeply \@log, [], 'nothing to say';
    is slurp($file), $text, 'the file is not touched';
    ok !-e "$file.bak", 'nor a backup';
  }

  $config->{tasks}->{web}->{memory} = 1024;
  $stack->{no_update} = 1;
  $stack->update_config;
  is_deeply \@log, ["config: changes to [$file] are not saved (--no-update)"], '--no-update';
  is slurp($file), $text, 'not saved';

  @log = ();
  $stack->{no_update} = 0;
  $stack->update_config;
  is_deeply \@log, ["config: saved [$file]"], 'changed';
  is LoadFile($file)->{tasks}->{web}->{memory},       1024, 'saved';
  is LoadFile("$file.bak")->{tasks}->{web}->{memory}, 512,  'the backup is the one before the change';

  # after an interrupted command
  delete $saved->{last_updated};
  YAML::DumpFile( $file, $saved );
  $config->{tasks}->{web}->{memory} = 512;
  $stack->update_config;
  ok LoadFile($file)->{last_updated}, 'saved if last_updated is missing';
};

subtest 'managed EFS' => sub {
  my %ready = (
    config     => { efs => { id => 'fs-1' }, security_groups => { fargate => { group_id => 'sg-task' } } },
    efs_group  => 'sg-efs',
    efs_groups => ['sg-efs'],
  );

  foreach my $test (
    [ 'authorized',       { authorized => 1 },         0 ],
    [ 'not authorized',   {},                          1 ],
    [ 'no group',         { efs_group => undef },      1 ],
    [ 'no mount targets', { efs_groups => [] },        1 ],
    [ 'no filesystem',    { config => { efs => {} } }, 1 ],
  ) {
    my ( $name, $args, $count ) = @{$test};
    my $stack = Local::Stack->new( %ready, %{$args}, dryrun => '(dryrun)' );

    @log = ();
    $stack->authorize_managed_efs;
    is App::FargateStack::Builder::count_resources( $stack->{required_resources} ), $count, $name;
    is scalar( grep {/authorizing.*[(]dryrun[)]/xsm} @log ),                        $count, 'message';
  }
};

subtest 'certificate that is pending' => sub {
  no warnings 'redefine'; ## no critic
  local *App::FargateStack::Builder::Certificate::_certificate_validation_zone = sub { return; };

  foreach my $test ( [ PENDING_VALIDATION => 1 ], [ ISSUED => 0 ] ) {
    my ( $status, $count ) = @{$test};
    my $stack = Local::Stack->new(
      dryrun      => '(dryrun)',
      acm         => Local::AWS->new,
      certificate => { CertificateArn => 'arn:cert',        Status => $status },
      config      => { domain         => 'app.example.com', tasks  => { web => { type => 'https' } } },
    );

    $stack->build_certificate('web');
    is App::FargateStack::Builder::count_resources( $stack->{required_resources} ), $count, $status;
  }
};

done_testing;
