#!/usr/bin/env perl

use strict;
use warnings;

use Carp;
use English qw(-no_match_vars);
use Errno qw(EROFS);
use Fcntl qw(O_CREAT O_EXCL O_WRONLY);
use File::Spec;

########################################################################
sub main {
########################################################################
  my $mount = $ENV{HAS_EFS_MOUNT} // croak 'HAS_EFS_MOUNT required';
  my $mode  = $ENV{EFS_SMOKE_MODE} // croak 'EFS_SMOKE_MODE required';
  my $token = $ENV{EFS_SMOKE_TOKEN} // croak 'EFS_SMOKE_TOKEN required';

  croak 'EFS_SMOKE_TOKEN must be nonempty'
    if !length $token;

  my $file = File::Spec->catfile( $mount, '.afs-smoke-marker' );

  if ( $mode eq 'write' ) {
    sysopen my $fh, $file, O_WRONLY | O_CREAT | O_EXCL, oct '0644'
      or croak "Could not create marker $file: $OS_ERROR";

    print {$fh} "$token\n"
      or croak "Could not write marker $file: $OS_ERROR";

    close $fh
      or croak "Could not close marker $file: $OS_ERROR";

    print "EFS marker written\n";

    return 0;
  }

  croak 'EFS_SMOKE_MODE must be write or read'
    if $mode ne 'read';

  open my $fh, '<', $file
    or croak "Could not read marker $file: $OS_ERROR";

  my $value = <$fh>;

  close $fh
    or croak "Could not close marker $file: $OS_ERROR";

  croak 'Retained EFS marker does not match'
    if !defined $value || $value ne "$token\n";

  # Opening the existing marker for writing without truncating it is
  # sufficient to verify the mount is read-only without altering data.
  if ( sysopen my $write, $file, O_WRONLY ) {
    close $write;
    croak 'EFS read-only mount unexpectedly permits writing';
  }

  croak "Expected a read-only mount: $OS_ERROR"
    if $OS_ERROR != EROFS;

  print "EFS marker recovered; read-only mount verified\n";

  return 0;
}

caller or exit main();

1;
