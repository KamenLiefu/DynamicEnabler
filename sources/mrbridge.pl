use strict;
use warnings;
use DynaLoader;

# 由系统自带的 Apple 签名 perl 加载桥接动态库，使 MediaRemote 调用被视为系统进程发起。
my $lib = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
my $sym = DynaLoader::dl_find_symbol($lib, "dynamic_island_bridge_main") or die "symbol not found";
my $run = DynaLoader::dl_install_xsub("main::run", $sym);
&$run();
