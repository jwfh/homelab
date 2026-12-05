locals {
  # Config is read for consistency with the other modules. The archive module
  # has no secrets of its own.
  config = local.local_config != null ? local.local_config : module.configuration[0].configuration

  # One raw line per message, exactly as received (no-parse keeps the <PRI> header),
  # one file per sender IP per day (receive time). The dollar signs are doubled so
  # Terraform leaves syslog-ng macros alone.
  syslog_ng_conf = <<-EOT
    @version: current

    options {
      create-dirs(yes);
      dir-perm(0755);
      perm(0644);
      use-dns(no);
      use-fqdn(no);
      keep-hostname(yes);
      log-msg-size(8192);
      stats(freq(0));
    };

    source s_net {
      network(transport("udp") port(5514) so-rcvbuf(4194304) flags(no-parse));
      network(transport("tcp") port(5514) max-connections(200) flags(no-parse));
    };

    destination d_archive {
      file("/archive/$${SOURCEIP}/$${R_YEAR}-$${R_MONTH}-$${R_DAY}.log"
           template("$${MSG}\n")
           create-dirs(yes));
    };

    log { source(s_net); destination(d_archive); };
  EOT
}
