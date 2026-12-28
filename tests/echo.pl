#!/usr/bin/perl
# Sends random bytes through an echo server on a Unix socket from several programs at once, and
# checks that exactly the same bytes come back and that the stream then ends.
# Usage: echo.pl SOCKET CLIENTS MEGABYTES
use strict;
use warnings;
use Digest::SHA;
use IO::Socket::UNIX;

my ($path, $clients, $megabytes) = @ARGV;

sub client {
    my $socket = IO::Socket::UNIX->new(Peer => $path) or die "could not connect: $!\n";
    open(my $random, '<:raw', '/dev/urandom') or die "$!\n";
    read($random, my $block, 1 << 20) == 1 << 20 or die "no random bytes\n";

    my $writer = fork() // die "$!\n";
    if (!$writer) {
        for (1 .. $megabytes) {
            my $sent = 0;
            while ($sent < length $block) {
                $sent += syswrite($socket, $block, length($block) - $sent, $sent) // die "write: $!\n";
            }
        }
        # Only this direction ends. What's on its way back must still arrive.
        shutdown($socket, 1);
        exit 0;
    }

    my $got = Digest::SHA->new(256);
    while (my $n = sysread($socket, my $part, 1 << 20) // die "read: $!\n") { $got->add($part) }
    waitpid($writer, 0);
    die "the writer failed\n" if $?;
    my $want = Digest::SHA->new(256);
    $want->add($block) for 1 .. $megabytes;
    die "different bytes came back\n" if $got->digest ne $want->digest;
}

for (1 .. $clients) {
    my $child = fork() // die "$!\n";
    next if $child;
    client();
    exit 0;
}
my $failed = 0;
while (wait() != -1) { $failed++ if $? }
die "$failed of $clients clients failed\n" if $failed;
