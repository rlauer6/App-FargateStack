#!/usr/bin/env perl

# help finds the same page each time, and every topic has a page

use strict;
use warnings;

use App::FargateStack::Constants;
use App::FargateStack::Help qw(find_help help_choices help_pages help_section help_topic);
use App::FargateStack::Pod;
use CLI::Simple::Utils qw(slurp);
use English qw(-no_match_vars);
use Pod::Usage;
use Test::More;

my $pod_file = $INC{'App/FargateStack/Pod.pm'};
my $pages    = help_pages($pod_file);

########################################################################
sub titles {
########################################################################
  my ($subject) = @_;

  return [ map { $_->{title} } find_help( $pages, $subject ) ];
}

########################################################################
sub show {
########################################################################
  my ($page) = @_;

  my $output = q{};
  open my $fh, '>', \$output or die "could not open string: $OS_ERROR\n";
  pod2usage( -input => $pod_file, -output => $fh, -exitval => 'NOEXIT', -verbose => 99, -sections => help_section($page) );
  close $fh or die "could not close string: $OS_ERROR\n";

  return $output;
}

########################################################################
# In a new process, because the order of a hash changes
########################################################################
sub run_help {
########################################################################
  my ( $seed, @subject ) = @_;

  local $ENV{PERL_HASH_SEED} = $seed;
  local $ENV{PAGER}          = 'cat';

  my @command = ( $EXECUTABLE_NAME, ( map {"-I$_"} @INC ), '-MApp::FargateStack' );

  open my $fh, '-|', @command, '-e', 'open STDERR, ">&STDOUT"; exit App::FargateStack->main', '--', 'help', @subject
    or die "could not run help: $OS_ERROR\n";
  my $output = do { local $INPUT_RECORD_SEPARATOR = undef; <$fh> };
  close $fh;

  return ( $output, $CHILD_ERROR >> 8 );
}

subtest 'topics' => sub {
  foreach my $name ( sort keys %HELP_SUBJECTS ) {
    my $title = $HELP_SUBJECTS{$name}->[0];

    is scalar( grep { $_->{title} eq $title } @{$pages} ), 1, "[$name] has one page";
    like $HELP_SUBJECTS{$name}->[1], qr/\S/xsm, 'and a description';
  }

  foreach my $name ( sort keys %HELP_ALIASES ) {
    is_deeply titles($name), titles( $HELP_ALIASES{$name} ), "alias [$name]";
    is scalar @{ titles($name) }, 1, 'one page';
  }
};

subtest 'commands' => sub {
  my $source   = slurp( $INC{'App/FargateStack/Pod.pm'} =~ s/\/Pod[.]pm\z/.pm/rxsm );
  my ($table)  = $source =~ /my\s%commands\s=\s[(](.*?)\n\s\s[)];/xsm;
  my @commands = grep { $_ ne 'default' } $table =~ /^\s{4}'?([[:lower:]-]+)'?\s+=>/gxsm;

  cmp_ok scalar @commands, '>', 30, 'found the commands';

  foreach my $command (@commands) {
    is_deeply titles($command), [ $HELP_ALIASES{$command} // $command ], $command;
  }
};

subtest 'pages' => sub {
  foreach my $page ( @{$pages} ) {
    my $output = show($page);
    $output =~ s/"//gxsm;

    my ($first) = split /\n/xsm, $output;

    # pod2usage changes this one
    my $title = $page->{title} eq 'SYNOPSIS' ? 'USAGE' : $page->{title} =~ s/"//grxsm;

    if ( $page->{level} < 4 ) {
      like $first, qr/\A\s*\Q$title\E:?\s*\z/xsmi, "shows [$title]";
    }
    else {
      like $output, qr/^\s*\Q$title\E:?\s*$/xsmi, "shows [$title] and its section";
    }
  }
};

subtest 'subjects' => sub {
  foreach my $test (
    [ 'overview',               'OVERVIEW' ],
    [ 'Configuration',          'CONFIGURATION' ],
    [ 'http services overview', 'Overview' ],
    [ '  task   size ',         'TASK SIZE' ],
    [ 'cloudwatch',             'CLOUDWATCH LOG GROUPS' ],
    [ 'the autoscaling key',    'The autoscaling keyword' ],
    [ 'deploy-s',               'deploy-service' ],
    [ 'logs',                   'logs' ],
  ) {
    is_deeply titles( $test->[0] ), [ $test->[1] ], "[$test->[0]]";
  }

  is_deeply titles($_), [], "[$_] not found" foreach ( 'zzz', q{}, '[', '.*' );
  cmp_ok scalar @{ titles('(') }, '>', 1, 'not a regular expression';

  my @notes = find_help( $pages, 'notes' );
  cmp_ok scalar @notes, '>', 1, 'same title more than once';
  like help_choices( $pages, 'notes', @notes ), qr/help\susage\snotes\n\z/xsm, 'chapter in the example';
};

subtest 'choices' => sub {
  my $text = help_choices( $pages, 'task', find_help( $pages, 'task' ) );

  like $text, qr/^\s\srun-task\s+command$/xsm,                     'command';
  like $text, qr/^\s\stask\ssize\s+topic$/xsm,                     'topic';
  like $text, qr/^\s\sScheduling\sa\sTask\s+SCHEDULED\sTASKS$/xsm, 'title and chapter';
  is scalar( grep { length > 79 } split /\n/xsm, $text ), 0, 'fits on a line';

  my ($example) = $text =~ /for\sexample:\shelp\s(.*)\n\z/xsm;
  is scalar @{ titles($example) }, 1, 'example finds one page';
};

subtest 'command line' => sub {
  foreach my $test (
    [ 'configuration', qr/\A\s*Configuration:\n/xsm,                 0 ],
    [ 'overview',      qr/\A\s*Overview:\n.*brief\sintroduction/xsm, 0 ],
    [ 'help',          qr/Help\sSubjects/xsm,                        0 ],
    [ 'delete',        qr/more\sthan\sone\spage/xsm,                 1 ],
    [ '(',             qr/more\sthan\sone\spage/xsm,                 1 ],
    [ 'zzz',           qr/'zzz'\swas\snot\sfound/xsm,                1 ],
  ) {
    my ( $subject, $expected, $status ) = @{$test};
    my ( $output, $exit ) = run_help( 1, $subject );

    like $output, $expected, "[$subject]";
    is $exit, $status, 'exit status';
    is_deeply [ run_help( $_, $subject ) ], [ $output, $exit ], 'same the next time' foreach ( 2, 3 );
  }
};

done_testing;
