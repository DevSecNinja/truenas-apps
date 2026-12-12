#!/usr/bin/perl
# Renders OPENCLAW_BROWSER_ALLOWED_DOMAINS (a SOPS-managed, comma-separated
# list) into Squid's dstdomain file on tmpfs, then starts Squid.
#
# Perl, because the chiseled Squid image ships only dash, perl and a few
# coreutils (no bash, sort or tr); the healthcheck already relies on perl.
#
# The allowlist is secret: nothing here may print an entry or its value, and
# Squid's own output is discarded because its diagnostics can name hosts.
# Missing, empty or malformed input aborts startup so the proxy never runs
# without an allowlist (the browser then cannot start either).
#
# Entry forms (ASCII hostnames, punycode for IDNs, case-insensitive):
#   host.example     that exact host only
#   *.host.example   host.example and every subdomain (".host.example" also works)
use strict;
use warnings;

my $out_path = $ENV{ALLOWLIST_FILE} // '/tmp/allowed-domains.txt';
my $squid    = $ENV{SQUID_BIN}      // '/usr/sbin/squid-gnutls';

sub fail {
    print STDERR "openclaw-browser-proxy: $_[0]\n";
    exit 1;
}

my $raw = delete $ENV{OPENCLAW_BROWSER_ALLOWED_DOMAINS};
$raw = '' unless defined $raw;
(my $probe = $raw) =~ s/[\s,]//g;
fail('OPENCLAW_BROWSER_ALLOWED_DOMAINS is unset or empty; refusing to start (deny by default)')
    if $probe eq '';

my $label = qr/[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?/;
my %entries;
my %wildcard_bases;
my $index = 0;

for my $item (split /,/, $raw, -1) {
    $index++;
    $item =~ s/^\s+|\s+$//g;
    next if $item eq '';
    $item = lc $item;
    fail("entry $index of OPENCLAW_BROWSER_ALLOWED_DOMAINS is malformed; refusing to start")
        if length($item) > 253 || $item !~ /\A(?:\*\.|\.)?(?:$label\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?\z/;
    $item =~ s/\A\*\././;
    $entries{$item} = 1;
    $wildcard_bases{ substr($item, 1) } = 1 if $item =~ /\A\./;
}

fail('OPENCLAW_BROWSER_ALLOWED_DOMAINS has no entries; refusing to start (deny by default)')
    unless %entries;

# Drop entries already covered by a wildcard: Squid rejects overlapping
# dstdomain keys and would log them, naming the hosts.
my @rendered;
for my $item (sort keys %entries) {
    my $name    = $item =~ s/\A\.//r;
    my $covered = ($item !~ /\A\./ && $wildcard_bases{$name}) ? 1 : 0;
    my $parent  = $name;
    while ($parent =~ s/\A[^.]+\.//) {
        $covered = 1 if $wildcard_bases{$parent};
    }
    push @rendered, $item unless $covered;
}

umask 0077;
open(my $fh, '>', $out_path) or fail('cannot write the rendered allowlist; refusing to start');
print {$fh} map { "$_\n" } @rendered;
close($fh) or fail('cannot write the rendered allowlist; refusing to start');

print STDERR "openclaw-browser-proxy: allowlist loaded; starting Squid\n";
open(STDERR, '>', '/dev/null');
exec { $squid } $squid, @ARGV or fail('cannot start Squid');
