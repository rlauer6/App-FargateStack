#!/usr/bin/env perl

# When a schedule runs, and the schedule command

use strict;
use warnings;

use App::Events;
use App::FargateStack;
use App::FargateStack::Schedule qw(describe_schedule format_run next_runs schedule_help);
use English qw(-no_match_vars);
use File::Temp qw(tempdir);
use JSON;
use POSIX qw(strftime tzset);
use Test::More;
use Time::Local qw(timegm);

# Friday, January 1, 2027, 12:30 UTC
my $now = timegm( 0, 30, 12, 1, 0, 2027 );

my @tests = (
  [ '0 7 ? * MON-FRI *', '2027-01-04 07:00', '2027-01-05 07:00', '2027-01-06 07:00' ],
  [ '0 2 * * ? *',       '2027-01-02 02:00', '2027-01-03 02:00', '2027-01-04 02:00' ],
  [ '31 12 * * ? *',     '2027-01-01 12:31', '2027-01-02 12:31', '2027-01-03 12:31' ],
  [ '30 12 * * ? *',     '2027-01-02 12:30', '2027-01-03 12:30', '2027-01-04 12:30' ],
  [ '0/15 * * * ? *',    '2027-01-01 12:45', '2027-01-01 13:00', '2027-01-01 13:15' ],
  [ '*/20 * * * ? *',    '2027-01-01 12:40', '2027-01-01 13:00', '2027-01-01 13:20' ],
  [ '5/30 9-10 * * ? *', '2027-01-02 09:05', '2027-01-02 09:35', '2027-01-02 10:05' ],
  [ '0 23 L * ? *',      '2027-01-31 23:00', '2027-02-28 23:00', '2027-03-31 23:00' ],
  [ '0 6 31 * ? *',      '2027-01-31 06:00', '2027-03-31 06:00', '2027-05-31 06:00' ],
  [ '0 6 29 2 ? *',      '2028-02-29 06:00', '2032-02-29 06:00', '2036-02-29 06:00' ],
  [ '0 6 1 JAN,JUL ? *', '2027-07-01 06:00', '2028-01-01 06:00', '2028-07-01 06:00' ],
  [ '0 6 1/10 * ? *',    '2027-01-11 06:00', '2027-01-21 06:00', '2027-01-31 06:00' ],
  # May 1 is a Saturday and August 1 is a Sunday
  [ '0 6 1W 5,8 ? *', '2027-05-03 06:00', '2027-08-02 06:00', '2028-05-01 06:00' ],
  # January 31 and February 28 are Sundays
  [ '0 6 LW * ? *', '2027-01-29 06:00', '2027-02-26 06:00', '2027-03-31 06:00' ],
  # the days of AWS start with 1 for Sunday
  [ '0 6 ? * 1 *',         '2027-01-03 06:00', '2027-01-10 06:00', '2027-01-17 06:00' ],
  [ '0 6 ? * 7 *',         '2027-01-02 06:00', '2027-01-09 06:00', '2027-01-16 06:00' ],
  [ '0 6 ? * L *',         '2027-01-02 06:00', '2027-01-09 06:00', '2027-01-16 06:00' ],
  [ '0 6 ? * FRI-SUN *',   '2027-01-02 06:00', '2027-01-03 06:00', '2027-01-08 06:00' ],
  [ '0 6 ? * 6L *',        '2027-01-29 06:00', '2027-02-26 06:00', '2027-03-26 06:00' ],
  [ '0 6 ? * 3#2 *',       '2027-01-12 06:00', '2027-02-09 06:00', '2027-03-09 06:00' ],
  [ '0 6 ? * MON#5 *',     '2027-03-29 06:00', '2027-05-31 06:00', '2027-08-30 06:00' ],
  [ '0 6 1 1 ? 2030',      '2030-01-01 06:00' ],
  [ '0 6 1 1 ? 2030-2031', '2030-01-01 06:00', '2031-01-01 06:00' ],
  ['0 6 31 2 ? *'],
  ['0 6 1 1 ? 2020'],
);

subtest 'next runs' => sub {
  foreach my $test (@tests) {
    my ( $fields, @expected ) = @{$test};

    my @runs = map { strftime( '%Y-%m-%d %H:%M', gmtime $_ ) } next_runs( "cron($fields)", after => $now );
    is_deeply \@runs, \@expected, $fields;
  }

  is_deeply [ next_runs('rate(5 minutes)') ], [], 'rate() has no fixed times';
  is scalar( next_runs( 'cron(0 2 * * ? *)', count => 1 ) ), 1, 'count';
};

########################################################################
sub with_time_zone {
########################################################################
  my ( $zone, $code ) = @_;

  local $ENV{TZ} = $zone;
  tzset();

  my @result = $code->();

  return @result;
}

subtest 'time zones' => sub {
  my $year   = 1900 + (gmtime)[5];
  my $winter = timegm( 0, 0, 2, 10, 0, $year );
  my $summer = timegm( 0, 0, 7, 10, 6, $year );

  my ( $utc, $local ) = with_time_zone( 'UTC', sub { return format_run($winter); } );
  like $utc, qr/\A\w{3}\sJan\s10\s02:00\sUTC\z/xsm, 'UTC';
  is $local, undef, 'not twice';

  # does not need the time zone database
  my $zone = 'EST5EDT,M3.2.0,M11.1.0';
  ( $utc, $local ) = with_time_zone( $zone, sub { return format_run($winter); } );
  like $local, qr/\A\w{3}\sJan\s\s9\s21:00\sEST\z/xsm, 'the day before';

  ( $utc, $local ) = with_time_zone( $zone, sub { return format_run($summer); } );
  like $local, qr/\A\w{3}\sJul\s10\s03:00\sEDT\z/xsm, 'daylight saving time';

  like + ( format_run( timegm( 0, 0, 7, 10, 6, $year + 1 ) ) )[0], qr/\s\Q@{[$year + 1]}\E\s07:00\sUTC\z/xsm, 'another year';

  tzset();
};

subtest 'description' => sub {
  is describe_schedule('rate(15 minutes)'), 'every 15 minutes, starting when the schedule is created', 'rate';
  is describe_schedule('rate(1 hour)'),     'every hour, starting when the schedule is created',       'rate of 1';
  like describe_schedule('cron(0 2 * * ? *)'), qr/\Anext\srun:\s\w{3}\s\w{3}\s[\s\d]\d\s(?:\d{4}\s)?02:00\sUTC/xsm, 'cron';
  is describe_schedule('cron(0 2 31 2 ? *)'), 'this schedule never runs', 'February 31';
};

{

  package Local::Command;

  sub new        { my ( $class, $output, @args ) = @_; return bless { output => $output, args => \@args }, $class; }
  sub get_args   { return @{ $_[0]->{args} }; }
  sub get_output { return $_[0]->{output}; }
}

########################################################################
sub run_schedule {
########################################################################
  my (@args) = @_;

  local $ENV{SCRIPT_NAME} = 'app-fargatestack';

  open my $stdout, '>&', \*STDOUT or die "could not save STDOUT: $OS_ERROR\n";
  close STDOUT or die "could not close STDOUT: $OS_ERROR\n";

  my $output = q{};
  open STDOUT, '>', \$output or die "could not capture STDOUT: $OS_ERROR\n";

  my $status = eval { return App::FargateStack::cmd_schedule( Local::Command->new(@args) ); };
  my $error  = $EVAL_ERROR;

  close STDOUT or die "could not close STDOUT: $OS_ERROR\n";
  open STDOUT, '>&', $stdout or die "could not restore STDOUT: $OS_ERROR\n";

  return ( $status, $output, $error );
}

subtest 'command' => sub {
  my ( $status, $output, $error ) = run_schedule( 'text', qw(weekdays at 07:00) );
  is $status, 0, 'success';
  like $output, qr/^schedule:\s+weekdays\sat\s07:00$/xsm,    'schedule';
  like $output, qr/^AWS:\s+\Qcron(0 7 ? * MON-FRI *)\E$/xsm, 'expression';
  is scalar( () = $output =~ /07:00\sUTC/gxsm ), 3, 'three runs';

  ( $status, $output ) = run_schedule( 'text', 'rate(5 minute)' );
  like $output, qr/^AWS:\s+\Qrate(5 minutes)\E$/xsm,                     'corrected';
  like $output, qr/^next\sruns:\severy\s5\sminutes,\sstarting\swhen/xsm, 'rate';

  ( $status, $output ) = run_schedule( 'json', '0 7 * * 1-5' );
  my $data = decode_json($output);
  is $data->{expression},            'cron(0 7 ? * MON-FRI *)', 'JSON expression';
  is scalar @{ $data->{next_runs} }, 3,                         'JSON runs';
  like $data->{next_runs}->[0], qr/\A\d{4}-\d\d-\d\dT07:00:00Z\z/xsm, 'ISO 8601';

  foreach my $args ( [], [q{?}] ) {
    ( $status, $output ) = run_schedule( 'text', @{$args} );
    is $status, 0,               'success';
    is $output, schedule_help(), 'help';
  }

  ( $status, $output, $error ) = run_schedule( 'text', qw(daily at 7) );
  like $error, qr/invalid\sschedule\s\[daily\sat\s7\]\n\[7\]\sis\snot\sa\sclear\stime/xsm, 'the reason';

  ( $status, $output, $error ) = run_schedule( 'text', 'cron(99 7 * * ? *)' );
  like $error, qr/AWS\sdoes\snot\saccept\sit/xsm, 'not valid for AWS';
};

subtest 'help schedule' => sub {
  my @inc = map { ( '-I', $_ ) } grep { !ref } @INC;

  local $ENV{HOME} = tempdir( CLEANUP => 1 );

  open my $fh, '-|', $EXECUTABLE_NAME, @inc, '-MApp::FargateStack', '-e', 'exit App::FargateStack->main', qw(-- help schedule)
    or die "could not run help: $OS_ERROR\n";
  my $output = do { local $RS = undef; <$fh> };

  ok close $fh, 'success';
  is $output, schedule_help(), 'one page';
};

done_testing;
