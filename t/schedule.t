#!/usr/bin/env perl

use strict;
use warnings;

use App::Events;
use Test::More;

my $year   = 1901 + (localtime)[5];
my $events = bless {}, 'App::Events';

subtest 'valid expressions' => sub {
  my %expressions = (
    'rate(5 minutes)'          => 'rate(5 minutes)',
    'rate(1 minute)'           => 'rate(1 minute)',
    'rate(1 hour)'             => 'rate(1 hour)',
    'rate(1 day)'              => 'rate(1 day)',
    'rate(90 minutes)'         => 'rate(90 minutes)',
    'rate(1 days)'             => 'rate(1 day)',
    'rate(5 minute)'           => 'rate(5 minutes)',
    'rate(5  minutes)'         => 'rate(5 minutes)',
    'cron(0 10 * * ? *)'       => 'cron(0 10 * * ? *)',
    'cron(0 10 * * * *)'       => 'cron(0 10 * * ? *)',
    'cron(0 10 1 * * *)'       => 'cron(0 10 1 * ? *)',
    'cron(0 10 * * MON *)'     => 'cron(0 10 ? * MON *)',
    'cron(0/5 * * * ? *)'      => 'cron(0/5 * * * ? *)',
    'cron(0 10 ? * MON-FRI *)' => 'cron(0 10 ? * MON-FRI *)',
  );

  foreach my $schedule ( sort keys %expressions ) {
    my $result = $events->validate_schedule($schedule);
    is $result, $expressions{$schedule}, $schedule;
    is $events->validate_schedule($result), $result, 'result is stable';
  }
};

subtest 'invalid expressions' => sub {
  my @expressions = (
    1, q{}, undef, 'nonsense', 'rate()', 'rate(5)', 'rate(0 minutes)', 'rate(-1 minutes)', 'rate(5 weeks)', 'rate(five minutes)',
    'cron(0 10 * * ?)', 'cron(0 10 ? * ? *)', 'cron(0 10 1 * MON *)', 'cron(0 25 * * ? *)', "at($year-01-01T00:00:00)",
  );

  ok !$events->validate_schedule($_), sprintf '[%s] rejected', $_ // 'undef' foreach @expressions;
};

done_testing;

1;
