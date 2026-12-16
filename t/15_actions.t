#!/usr/bin/perl
#------------------------------------------------------------------------------
# Actions report: tuning commands built from the collected statistics.
#
#   - rules evaluated on the PG18 fixture (actions, checks without action and
#     checks not evaluated),
#   - rules triggered by modified system information and kernel statistics,
#   - script grouping all the commands,
#   - --disable-actions option and Actions menu.
#------------------------------------------------------------------------------
use strict;
use warnings;
use FindBin;
use lib "$FindBin::Bin/lib";
use Test::More;
use PgcluuTest;
use IO::File;

my $root = root_dir();

# Return the rows of the tables of the actions page: a hash of section
# (kernel, postgresql) and kind (action, ok, na) to a hash of check title
# to the text of the row.
sub parse_actions
{
	my $file = shift;

	my %res = ();
	local $/;
	open(my $fh, '<', $file) or return \%res;
	my $html = <$fh>;
	close($fh);
	while ($html =~ /<table class="table table-striped" id="actions-(kernel|postgresql)(-ok|-na)?-table">(.*?)<\/table>/gs)
	{
		my ($sec, $kind, $tbl) = ($1, $2 || '-action', $3);
		$kind =~ s/^-//;
		while ($tbl =~ /<tr>(<td>.*?)<\/tr>/gs)
		{
			my @cells = ($1 =~ /<td>(.*?)<\/td>/gs);
			my $title = ($kind eq 'action') ? $cells[1] : $cells[0];
			$res{$sec}{$kind}{$title} = join(' | ', @cells);
		}
	}
	($res{script}) = ($html =~ /<pre id="actions-script-content">\n(.*?)<\/pre>/s);
	$res{header} = ($html =~ /<div id="actions">.*?<h2>Actions<\/h2>\s*<p>(.*?)<\/p>/s) ? $1 : '';

	return \%res;
}

# Replace lines of a file with a list of [ regex, replacement ]
sub edit_file
{
	my ($file, @subst) = @_;

	local $/;
	open(my $fh, '<', $file) or die "FATAL: can not read $file, $!\n";
	my $txt = <$fh>;
	close($fh);
	foreach my $s (@subst) {
		my ($re, $rep) = @$s;
		$txt =~ s/$re/$rep/mg or die "FATAL: $re not found in $file\n";
	}
	open($fh, '>', $file) or die "FATAL: can not write $file, $!\n";
	print $fh $txt;
	close($fh);
}

sub run_report
{
	my ($in, @opts) = @_;

	my $out = tmp_dir();
	my ($rc, $stdout, $stderr) = run_cmd($^X, "$root/pgcluu", '-S', @opts, '-o', $out, $in);
	is($rc, 0, "pgcluu exits with 0") or diag($stderr);
	my @errors = grep { !/No pidstat data file found|Continuing normally/ && /\S/ } split(/\n/, $stderr . $stdout);
	is_deeply(\@errors, [], "no error or warning") or diag(join("\n", @errors));

	return $out;
}

####
# PG18 fixture as collected
####
my $out = run_report(fixture_dir('pg18'));
ok(-e "$out/actions.html", 'pg18: actions.html is generated');
my $a = parse_actions("$out/actions.html");

like($a->{header}, qr/Statistics collected from \S+ \S+ to \S+ \S+ \([\d.]+ hours\)\. <b>The period is shorter than 24 hours/, 'pg18: collect period and short period warning');

ok(exists $a->{kernel}{action}{'Scheduler autogroup'}, 'pg18: scheduler autogroup is an action');
like($a->{kernel}{action}{'Scheduler autogroup'}, qr/sysctl -w kernel\.sched_autogroup_enabled=0/, 'pg18: sysctl command for the scheduler autogroup');
like($a->{kernel}{ok}{'Transparent Huge Pages'}, qr/mode is <b>madvise<\/b>/, 'pg18: THP in madvise mode needs no action');
like($a->{kernel}{ok}{'Pressure stall information'}, qr/is collected/, 'pg18: PSI is collected');
like($a->{kernel}{ok}{'Swappiness'}, qr/No swap space/, 'pg18: no swap space');
like($a->{kernel}{ok}{'NUMA zone reclaim'}, qr/1 NUMA node/, 'pg18: one NUMA node');
like($a->{kernel}{ok}{'I/O scheduler'}, qr/No non rotational device/, 'pg18: I/O scheduler');
like($a->{kernel}{ok}{'Dirty page cache limits'}, qr/vm\.dirty_background_ratio = 10% allows about/, 'pg18: dirty limits on a small memory');
like($a->{kernel}{ok}{'Open files limit'}, qr/\(1024\) is above max_files_per_process \(1000\)/, 'pg18: open files limit');
like($a->{kernel}{ok}{'Huge pages for the shared memory'}, qr/huge pages are not needed below/, 'pg18: small shared memory needs no huge pages');

# The script groups the sysctl parameters in a single file
like($a->{script}, qr/cat &gt; \/etc\/sysctl\.d\/99-pgcluu\.conf &lt;&lt;'EOF'\n(?:[^\n]+ = [^\n]+\n)*kernel\.sched_autogroup_enabled = 0\n(?:[^\n]+ = [^\n]+\n)*EOF\nsysctl --system\n/s, 'pg18: script writes the sysctl file');

# The menu links to the page
my $index = do { local $/; open(my $fh, '<', "$out/index.html") or die; <$fh> };
like($index, qr/<li id="menu-actions" class="dropdown">/, 'pg18: Actions menu');
like($index, qr/href="actions\.html#actions-kernel"/, 'pg18: Actions menu links to the kernel section');

####
# Modified system information and kernel statistics
####
my $in = tmp_dir();
copy_dir(fixture_dir('pg18'), $in);
edit_file("$in/sysinfo.txt",
	[ qr/^\/sys\/kernel\/mm\/transparent_hugepage\/enabled: .*$/m, '/sys/kernel/mm/transparent_hugepage/enabled: [always] madvise never' ],
	[ qr/^kernel\.sched_autogroup_enabled = 1$/m, 'kernel.sched_autogroup_enabled = 0' ],
	[ qr/^MemTotal: .*$/m, 'MemTotal:       65311948 kB' ],
	[ qr/^numa_nodes: 1$/m, 'numa_nodes: 2' ],
	[ qr/^vm\.zone_reclaim_mode = 0$/m, 'vm.zone_reclaim_mode = 1' ],
	[ qr/^SwapTotal: .*$/m, 'SwapTotal:       4194300 kB' ],
	[ qr/^limit open files: .*$/m, 'limit open files: 512 / 20000' ],
);
edit_file("$in/kernel_stats.csv", [ qr/^.*;psi_.*\n/m, '' ]);

# vdb: non rotational device using the bfq scheduler
my $si = do { local $/; open(my $fh, '<', "$in/sysinfo.txt") or die; <$fh> };
$si =~ s/(Device : vdb\n\/queue\/scheduler : none )\[mq-deadline\] kyber bfq /${1}mq-deadline kyber [bfq] / or die "FATAL: vdb scheduler not found\n";
$si =~ s/(Device : vdb\n(?:\/queue\/[^\n]*\n)*?\/queue\/rotational : )1/${1}0/ or die "FATAL: vdb rotational not found\n";
open(my $sfh, '>', "$in/sysinfo.txt") or die; print $sfh $si; close($sfh);

$out = run_report($in);
$a = parse_actions("$out/actions.html");

like($a->{kernel}{action}{'Transparent Huge Pages'}, qr/echo never &gt; \/sys\/kernel\/mm\/transparent_hugepage\/enabled/, 'THP always: runtime command');
like($a->{kernel}{action}{'Transparent Huge Pages'}, qr/sed -i 's\/\^GRUB_CMDLINE_LINUX_DEFAULT=&quot;\/&amp;transparent_hugepage=never \/' \/etc\/default\/grub\nupdate-grub/, 'THP always: grub configuration on an Ubuntu system');
like($a->{kernel}{action}{'Transparent Huge Pages'}, qr/huge pages allocated at page fault and \d+ fallbacks/, 'THP always: kernel counters in the finding');
like($a->{kernel}{ok}{'Scheduler autogroup'}, qr/is 0/, 'scheduler autogroup disabled');
like($a->{kernel}{action}{'Dirty page cache limits'}, qr/vm\.dirty_background_bytes=268435456.*vm\.dirty_bytes=1073741824/s, 'large memory: dirty limits in bytes');
like($a->{kernel}{action}{'NUMA zone reclaim'}, qr/label-danger.*sysctl -w vm\.zone_reclaim_mode=0/s, 'NUMA zone reclaim: high priority action');
like($a->{kernel}{action}{'I/O scheduler'}, qr/<b>vdb<\/b> \(bfq\).*echo mq-deadline &gt; \/sys\/block\/vdb\/queue\/scheduler/s, 'bfq on a non rotational device');
like($a->{kernel}{action}{'Pressure stall information'}, qr/&amp;psi=1 /, 'PSI not collected: kernel parameter');
like($a->{kernel}{action}{'Swappiness'}, qr/sysctl -w vm\.swappiness=1/, 'swap space with swappiness 60');
like($a->{kernel}{action}{'Open files limit'}, qr/\(<b>512<\/b>\) is lower than max_files_per_process \(1000\).*\/etc\/systemd\/system\/postgresql\@18-main\.service\.d/s, 'open files limit: systemd drop-in of the service');
like($a->{kernel}{action}{'Memory overcommit'}, qr/To be checked according to the context.*sysctl -w vm\.overcommit_memory=2.*sysctl -w vm\.overcommit_ratio=80/s, 'strict overcommit with a ratio of 80');
like($a->{script}, qr/# Kernel command line, applied at next reboot\nsed -i 's\/\^GRUB_CMDLINE_LINUX_DEFAULT=&quot;\/&amp;transparent_hugepage=never psi=1 \/' \/etc\/default\/grub\nupdate-grub\n/, 'script: all the kernel parameters in a single command');

# Actions are sorted by priority
my $html = do { local $/; open(my $fh, '<', "$out/actions.html") or die; <$fh> };
ok(index($html, 'NUMA zone reclaim') < index($html, 'Swappiness</td><td>vm.swappiness'), 'actions sorted by priority');

####
# Rules not evaluated when the data is missing
####
$in = tmp_dir();
copy_dir(fixture_dir('pg18'), $in);
unlink("$in/kernel_stats.csv");
# RHEL system with THP always
edit_file("$in/sysinfo.txt",
	[ qr/^ID=ubuntu$/m, 'ID=rhel' ],
	[ qr/^ID_LIKE=debian$/m, 'ID_LIKE=fedora' ],
	[ qr/^\/sys\/kernel\/mm\/transparent_hugepage\/enabled: .*$/m, '/sys/kernel/mm/transparent_hugepage/enabled: [always] madvise never' ],
);
$out = run_report($in);
$a = parse_actions("$out/actions.html");
like($a->{kernel}{na}{'Pressure stall information'}, qr/kernel_stats\.csv/, 'no kernel_stats.csv: PSI not evaluated');
like($a->{kernel}{na}{'Memory reclaim watermarks'}, qr/allocstall/, 'no kernel_stats.csv: watermarks not evaluated');
like($a->{kernel}{action}{'Transparent Huge Pages'}, qr/grubby --update-kernel=ALL --args=&quot;transparent_hugepage=never&quot;/, 'THP always: grubby on a RHEL system');
unlike($a->{kernel}{action}{'Transparent Huge Pages'}, qr/During the period/, 'THP always without kernel counters');

####
# --disable-actions
####
$out = run_report(fixture_dir('pg18'), '--disable-actions');
ok(!-e "$out/actions.html", '--disable-actions: no actions.html');
$index = do { local $/; open(my $fh, '<', "$out/index.html") or die; <$fh> };
unlike($index, qr/menu-actions/, '--disable-actions: no Actions menu');

done_testing();
