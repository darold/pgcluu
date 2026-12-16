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
	$res{header} = ($html =~ /<div id="actions">.*?<h2>Actions<\/h2>\s*(.*?)<\/div>/s) ? $1 : '';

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

# PostgreSQL checks
like($a->{postgresql}{action}{'Checkpoints'}, qr/100\.0%<\/b> of the checkpoints were requested \(59 requested, 0 scheduled\).*ALTER SYSTEM SET max_wal_size = '128MB';\nSELECT pg_reload_conf\(\);/s, 'pg18: requested checkpoints, max_wal_size doubled');
like($a->{postgresql}{action}{'Temporary files logging'}, qr/<b>9<\/b> temporary files.*ALTER SYSTEM SET log_temp_files = 0;/s, 'pg18: temporary files not logged');
like($a->{postgresql}{action}{'Shared buffers'}, qr/cache hit ratio 87\.64%.*ALTER SYSTEM SET shared_buffers = '896MB';/s, 'pg18: low cache hit ratio, shared_buffers 25% of the memory');
like($a->{postgresql}{ok}{'Maximum number of connections'}, qr/max_connections = 100, at most 1 connections/, 'pg18: max_connections');
like($a->{postgresql}{ok}{'Huge pages'}, qr/huge_pages is try, shared memory size is 27\.00 MB/, 'pg18: small shared memory');
like($a->{postgresql}{ok}{'I/O timing'}, qr/track_io_timing is on/, 'pg18: track_io_timing');
like($a->{postgresql}{ok}{'Data checksums'}, qr/enabled/, 'pg18: data checksums');
like($a->{postgresql}{ok}{'I/O settings for SSD storage'}, qr/Some devices are rotational/, 'pg18: rotational devices');
like($a->{postgresql}{ok}{'Effective cache size'}, qr/102\.4% of the memory/, 'pg18: effective_cache_size');
like($a->{script}, qr/--\n-- PostgreSQL \(as superuser, with psql\)\n--\nALTER SYSTEM SET max_wal_size = '128MB';\nALTER SYSTEM SET log_temp_files = 0;\nSELECT pg_reload_conf\(\);\n-- The following settings need a restart of PostgreSQL\nALTER SYSTEM SET shared_buffers = '896MB';\n/, 'pg18: script groups the ALTER SYSTEM commands by reload and restart');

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
edit_file("$in/pg_settings.csv",
	[ qr/;max_connections;100;;postmaster;configuration file;100;100;f$/m, ';max_connections;10000;;postmaster;configuration file;100;100;f' ],
	[ qr/;track_io_timing;on;(.*)$/m, ';track_io_timing;off;;superuser;default;off;off;f' ],
	[ qr/;shared_memory_size;27;MB;(.*)$/m, ';shared_memory_size;8677;MB;internal;default;0;8677;f' ],
	[ qr/;shared_memory_size_in_huge_pages;14;(.*)$/m, ';shared_memory_size_in_huge_pages;4339;;internal;default;-1;4339;f' ],
	[ qr/;work_mem;4096;kB;user;default;4096;4096;f$/m, ';work_mem;4096;kB;user;default;4096;4096;t' ],
	[ qr/;effective_io_concurrency;(\d+);(.*)$/m, ';effective_io_concurrency;1;;user;default;1;1;f' ],
);
# Sessions idle in transaction
edit_file("$in/pg_stat_connections.csv", [ qr/^(2026-10-05 15:44:47\+00);1;1;0;0;postgres$/m, '2026-10-05 15:44:47+00;9;1;0;7;postgres' ]);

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
like($a->{kernel}{action}{'Huge pages for the shared memory'}, qr/<b>4339<\/b> huge pages of 2\.00 MB.*sysctl -w vm\.nr_hugepages=4339/s, 'large shared memory: vm.nr_hugepages');
like($a->{kernel}{action}{'Memory overcommit'}, qr/vm\.overcommit_ratio = 80 the commit limit would be 47\.\d\d GB/, 'strict overcommit: huge pages excluded from the commit limit');
like($a->{postgresql}{action}{'Maximum number of connections'}, qr/label-danger.*max_connections = <b>10000<\/b> while at most <b>9<\/b> connections have been observed \(2026-10-05 15:44:47\).*ALTER SYSTEM SET max_connections = 100;/s, 'max_connections far above the connections observed');
like($a->{postgresql}{action}{'Huge pages'}, qr/huge_pages is <b>try<\/b> with a shared memory of 8\.47 GB.*ALTER SYSTEM SET huge_pages = 'on';/s, 'huge_pages on for a large shared memory');
like($a->{postgresql}{action}{'I/O timing'}, qr/ALTER SYSTEM SET track_io_timing = 'on';/, 'track_io_timing off');
like($a->{postgresql}{action}{'Settings pending restart'}, qr/<b>work_mem<\/b>/, 'setting pending restart');
like($a->{postgresql}{action}{'Sessions idle in transaction'}, qr/Up to <b>7<\/b> sessions idle in transaction \(2026-10-05 15:44:47\).*To be checked with the applications.*idle_in_transaction_session_timeout = '10min'/s, 'sessions idle in transaction');
like($a->{postgresql}{ok}{'I/O settings for SSD storage'}, qr/Some devices are rotational/, 'vda is still rotational');
like($a->{script}, qr/# PostgreSQL server \(as the postgres user\)\n#\n# Settings pending restart: Restart of PostgreSQL\n# restart PostgreSQL/, 'script: PostgreSQL shell commands are not in the kernel part');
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
edit_file("$in/sysinfo.txt", [ qr/^\/queue\/rotational : 1$/m, '/queue/rotational : 0' ]);
$out = run_report($in);
$a = parse_actions("$out/actions.html");
like($a->{kernel}{na}{'Pressure stall information'}, qr/kernel_stats\.csv/, 'no kernel_stats.csv: PSI not evaluated');
like($a->{kernel}{na}{'Memory reclaim watermarks'}, qr/allocstall/, 'no kernel_stats.csv: watermarks not evaluated');
like($a->{kernel}{action}{'Transparent Huge Pages'}, qr/grubby --update-kernel=ALL --args=&quot;transparent_hugepage=never&quot;/, 'THP always: grubby on a RHEL system');
unlike($a->{kernel}{action}{'Transparent Huge Pages'}, qr/During the period/, 'THP always without kernel counters');
like($a->{postgresql}{action}{'I/O settings for SSD storage'}, qr/random_page_cost = <b>4<\/b>, effective_io_concurrency = <b>16<\/b>, maintenance_io_concurrency = <b>16<\/b> are set for rotational disks.*ALTER SYSTEM SET random_page_cost = 1\.1;\nALTER SYSTEM SET effective_io_concurrency = 200;\nALTER SYSTEM SET maintenance_io_concurrency = 200;\nSELECT pg_reload_conf\(\);/s, 'SSD: random_page_cost and I/O concurrency');

####
# PG16 fixture: no system information
####
$out = run_report(fixture_dir('pg16'));
$a = parse_actions("$out/actions.html");
ok(!exists $a->{kernel}, 'pg16: no kernel section without sysinfo.txt');
like($a->{header}, qr/No Kernel check could be evaluated: the system information \(sysinfo\.txt\) has not been collected/, 'pg16: kernel checks not evaluated in the header');
like($a->{postgresql}{na}{'Shared buffers'}, qr/MemTotal/, 'pg16: shared_buffers not evaluated without sysinfo.txt');
like($a->{postgresql}{action}{'Data checksums'}, qr/pg_checksums --enable --progress -D \$PGDATA/, 'pg16: data checksums disabled');
$index = do { local $/; open(my $fh, '<', "$out/index.html") or die; <$fh> };
unlike($index, qr/menu-actions-kernel/, 'pg16: no Kernel entry in the Actions menu');
like($index, qr/menu-actions-postgresql/, 'pg16: PostgreSQL entry in the Actions menu');


####
# --disable-actions
####
$out = run_report(fixture_dir('pg18'), '--disable-actions');
ok(!-e "$out/actions.html", '--disable-actions: no actions.html');
$index = do { local $/; open(my $fh, '<', "$out/index.html") or die; <$fh> };
unlike($index, qr/menu-actions/, '--disable-actions: no Actions menu');

done_testing();
