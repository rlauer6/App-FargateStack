#!/usr/bin/env perl

# Schedules in plain words and lines from a crontab

use strict;
use warnings;

use App::Events;
use App::FargateStack::Pod;
use App::FargateStack::Schedule qw(parse_schedule schedule_help validate_schedule);
use English qw(-no_match_vars);
use Test::More;
use YAML qw(Dump Load);

my $events = bless {}, 'App::Events';

my %phrases = (
  'every 15 minutes'           => 'rate(15 minutes)',
  'every 1 hour'               => 'rate(1 hour)',
  'every hour'                 => 'rate(1 hour)',
  'every 2 days'               => 'rate(2 days)',
  'daily at 02:00'             => 'cron(0 2 * * ? *)',
  'every day at 2:00'          => 'cron(0 2 * * ? *)',
  '  Daily   at 7AM '          => 'cron(0 7 * * ? *)',
  'daily at 12am'              => 'cron(0 0 * * ? *)',
  'daily at 12pm'              => 'cron(0 12 * * ? *)',
  'daily at 11:30 pm'          => 'cron(30 23 * * ? *)',
  'weekdays at 07:00'          => 'cron(0 7 ? * MON-FRI *)',
  'every weekday at 7am'       => 'cron(0 7 ? * MON-FRI *)',
  'weekends at 10:00'          => 'cron(0 10 ? * SUN,SAT *)',
  'mon,wed at 18:30'           => 'cron(30 18 ? * MON,WED *)',
  'mon, wed, and fri at 09:08' => 'cron(8 9 ? * MON,WED,FRI *)',
  'Mondays at 9:00'            => 'cron(0 9 ? * MON *)',
  'every Tuesday at 9:00'      => 'cron(0 9 ? * TUE *)',
  'mon-thu at 9:00'            => 'cron(0 9 ? * MON-THU *)',
  'fri-mon at 9:00'            => 'cron(0 9 ? * SUN,MON,FRI,SAT *)',
  'sun-sat at 9:00'            => 'cron(0 9 * * ? *)',
  'monthly on 1 at 06:00'      => 'cron(0 6 1 * ? *)',
  'monthly on the 15th at 6am' => 'cron(0 6 15 * ? *)',
  'monthly on last at 23:00'   => 'cron(0 23 L * ? *)',
);

# The days of a crontab start with 0 for Sunday, and those of AWS with 1.
my %crontab = (
  '0 7 * * 1-5'     => 'cron(0 7 ? * MON-FRI *)',
  '0 7 * * mon-fri' => 'cron(0 7 ? * MON-FRI *)',
  '0 7 * * 0'       => 'cron(0 7 ? * SUN *)',
  '0 7 * * 7'       => 'cron(0 7 ? * SUN *)',
  '0 7 * * 6,0'     => 'cron(0 7 ? * SUN,SAT *)',
  '0 7 * * 5-7'     => 'cron(0 7 ? * SUN,FRI,SAT *)',
  '0 7 * * */2'     => 'cron(0 7 ? * SUN,TUE,THU,SAT *)',
  '0 7 * * 0-6'     => 'cron(0 7 * * ? *)',
  '*/15 * * * *'    => 'cron(0/15 * * * ? *)',
  '0  2  *  *  *'   => 'cron(0 2 * * ? *)',
  '30 9-17 * * *'   => 'cron(30 9-17 * * ? *)',
  '0 9-17/4 * * *'  => 'cron(0 9,13,17 * * ? *)',
  '5,10-12 * * * *' => 'cron(5,10,11,12 * * * ? *)',
  '0 7 */2 * *'     => 'cron(0 7 1/2 * ? *)',
  '0 7 1,15 * *'    => 'cron(0 7 1,15 * ? *)',
  '0 7 1 jan,jul *' => 'cron(0 7 1 1,7 ? *)',
  '0 7 1 */3 *'     => 'cron(0 7 1 1/3 ? *)',
);

# returned as they are
my %aws = (
  'cron(0 2 * * ? *)' => 'cron(0 2 * * ? *)',
  'rate(5 minute)'    => 'rate(5 minute)',
  '0 2 ? * MON-FRI *' => 'cron(0 2 ? * MON-FRI *)',
);

foreach my $test ( [ phrases => \%phrases ], [ crontab => \%crontab ], [ aws => \%aws ] ) {
  my ( $name, $schedules ) = @{$test};

  subtest $name => sub {
    foreach my $schedule ( sort keys %{$schedules} ) {
      my ( $expression, $reason ) = parse_schedule($schedule);

      is $expression, $schedules->{$schedule}, $schedule;
      is $reason,     undef,                   'no error';
      ok $events->validate_schedule($expression), 'valid for AWS';

      is Load( Dump( { schedule => $schedule } ) )->{schedule}, $schedule, 'kept in YAML';
    }
  };
}

my %invalid = (
  q{}                           => qr/not\sa\sphrase/xsm,
  'nonsense'                    => qr/not\sa\sphrase/xsm,
  '7am'                         => qr/not\sa\sphrase/xsm,
  'weekly at 7am'               => qr/not\sa\sphrase/xsm,
  'mon,foo at 7am'              => qr/not\sa\sphrase/xsm,
  'daily at 7'                  => qr/\[7\]\sis\snot\sa\sclear\stime/xsm,
  'daily at 24:00'              => qr/not\sa\sclear\stime/xsm,
  'daily at 07:60'              => qr/not\sa\sclear\stime/xsm,
  'daily at 13pm'               => qr/not\sa\sclear\stime/xsm,
  'daily at 0am'                => qr/not\sa\sclear\stime/xsm,
  'every 0 minutes'             => qr/greater\sthan\s0/xsm,
  'monthly on 0 at 06:00'       => qr/no\sday\s\[0\]/xsm,
  'monthly on 32 at 06:00'      => qr/no\sday\s\[32\]/xsm,
  '0 7 * *'                     => qr/needs\s5\sfields/xsm,
  '0 7 * * 1-5 /usr/bin/report' => qr/without\sthe\scommand/xsm,
  '0 7 1 * 1'                   => qr/use\stwo\stasks/xsm,
  '60 7 * * *'                  => qr/\[60\]\sis\snot\svalid\sfor\sthe\sminute/xsm,
  '0 17-9 * * *'                => qr/\[17-9\]\sis\snot\svalid\sfor\sthe\shour/xsm,
  '0 7 0 * *'                   => qr/not\svalid\sfor\sthe\sday\sof\sthe\smonth/xsm,
  '0 7 1 foo *'                 => qr/\[foo\]\sis\snot\svalid\sfor\sthe\smonth/xsm,
  '0 7 * * 8'                   => qr/not\svalid\sfor\sthe\sday\sof\sthe\sweek/xsm,
  '*/0 * * * *'                 => qr/not\svalid\sfor\sthe\sminute/xsm,
  '1, * * * *'                  => qr/not\svalid\sfor\sthe\sminute/xsm,
);

subtest 'not valid' => sub {
  foreach my $schedule ( sort keys %invalid ) {
    my ( $expression, $reason ) = parse_schedule($schedule);

    is $expression, undef, "[$schedule]";
    like $reason, $invalid{$schedule}, 'says why';
  }

  my ( $expression, $reason ) = parse_schedule(undef);
  is $expression, undef, 'undef';
};

subtest 'help' => sub {
  my $help = schedule_help();

  my @examples = grep { @{$_} } @App::FargateStack::Schedule::EXAMPLES;
  ok @examples > 5, 'has examples';

  open my $fh, '<', $INC{'App/FargateStack/Pod.pm'} or die "could not read the documentation: $OS_ERROR\n";
  my $pod = do { local $RS = undef; <$fh> };
  close $fh or die "could not read the documentation: $OS_ERROR\n";

  foreach my $example (@examples) {
    my ( $schedule, $note ) = @{$example};

    ok eval { validate_schedule($schedule) }, "[$schedule] works"
      or diag $EVAL_ERROR;
    like $help, qr/^\s\s\Q$schedule\E\s+\Q$note\E$/xsm, 'and is in the help';

    next
      if $schedule !~ /\sat\s|\Aevery/xsm;

    like $pod, qr/^\s\s\Q$schedule\E\s+\Q$note\E$/xsm, 'and in the documentation';
  }

  ok( ( split /\n/xsm, $help ) <= 24, 'fits on a screen' );
  is scalar( grep { length > 79 } split /\n/xsm, $help ), 0, 'and in its width';
  like $help, qr/All\stimes\sare\sin\sUTC/xsm, 'UTC';

  ok !eval { validate_schedule('daily at 7') }, 'not valid';
  like $EVAL_ERROR, qr/\AERROR:\sinvalid\sschedule\s\[daily\sat\s7\]\n\[7\]\sis\snot\sa\sclear\stime.*\n\n\Q$help\E\z/xsm,
    'reason and help';
};

done_testing;
