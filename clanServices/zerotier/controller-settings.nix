# Shared controller settings - used by both clanCore and clanServices
{ config }:
let
  cfg = config.clan.core.networking.zerotier;
in
{
  authTokens = [ null ];
  authorizationEndpoint = "";
  capabilities = [ ];
  clientId = "";
  dns = { };
  enableBroadcast = true;
  id = cfg.networkId;
  ipAssignmentPools = [ ];
  mtu = 2800;
  multicastLimit = 32;
  name = cfg.name;
  uwid = cfg.networkId;
  objtype = "network";
  private = !cfg.controller.public;
  remoteTraceLevel = 0;
  remoteTraceTarget = null;
  revision = 1;
  routes = [ ];
  rules = [
    {
      not = false;
      "or" = false;
      type = "ACTION_ACCEPT";
    }
  ];
  rulesSource = "";
  ssoEnabled = false;
  tags = [ ];
  v4AssignMode = {
    zt = false;
  };
  v6AssignMode = {
    "6plane" = false;
    rfc4193 = true;
    zt = false;
  };
}
