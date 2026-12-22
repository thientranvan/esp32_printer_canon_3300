#!/usr/bin/perl
use strict;
use warnings;
use Time::HiRes ();
$ENV{LC_ALL}='C';

# One user-session watcher for all installed stations. No USB or server reports.
# CUPS job IDs are global and increasing: anything above the highest seen ID is new.
sub new_jobs {
    my ($text,$max)=@_;my %queues;my $top=$$max;
    for my $line (split /\n/,$text){
        my ($queue,$id)=$line =~ /\A(\S+)-([0-9]+)\s/ or next;
        $queues{$queue}=1 if defined($$max) && $id>$$max && $queue =~ /\AESP32_esp32[0-9a-f]{12}\z/;
        $top=$id if !defined($top) || $id>$top;
    }
    $$max=$top//0;
    my @new=sort keys %queues;return @new;
}
if(@ARGV && $ARGV[0] eq '--self-test'){
    my $max;
    die 'Historical job opened' if new_jobs("ESP32_esp3298c377a136b0-259 user 1\n",\$max);
    my @q=new_jobs("ESP32_esp3298c377a136b0-260 user 1\nESP32_esp321051db78a8fc-261 user 1\n",\$max);
    die 'New jobs missing' unless "@q" eq 'ESP32_esp321051db78a8fc ESP32_esp3298c377a136b0';
    die 'Repeated or invalid job' if new_jobs("ESP32_esp3298c377a136b0-260 user 1\nBAD-999 user 1\n",\$max);
    @q=new_jobs("ESP32_esp321051db78a8fc-1000 user 1\n",\$max);
    die 'Second station missing' unless @q==1 && $q[0] eq 'ESP32_esp321051db78a8fc';
    $max=undef;die 'Empty history blocked first job' if new_jobs('',\$max) || !new_jobs("ESP32_esp321051db78a8fc-1 user 1\n",\$max);
    print "PASS: shared Mac watcher detects new jobs once, ignores history/invalid queues\n";exit 0;
}
die 'No arguments expected' if @ARGV;
# Get-Jobs never writes the spool directory; job upload/state/purge does.
# stat() spawns no process: lpstat runs only on change (60 s safety net, 2 s if stat is denied).
my $max;my $sig='';my $next=0;
while(1){
    my $s=(Time::HiRes::stat('/private/var/spool/cups'))[9]//'';
    if($s ne $sig || time>=$next){
        $sig=$s;$next=time+2;
        if(open(my $jobs,'-|','/usr/bin/lpstat','-W','all','-o')){
            local $/;my $text=<$jobs>//'';
            if(close($jobs)){
                $next=time+(length($s)?60:2);
                for my $queue (new_jobs($text,\$max)){
                    my ($mac)=$queue =~ /\AESP32_esp32([0-9a-f]{12})\z/;
                    my $app="/Library/Printers/ESP32Printer/Status-esp32-$mac.app";
                    system('/usr/bin/open',$app) if -d $app;
                }
            }
        }
    }
    select(undef,undef,undef,0.5);
}
