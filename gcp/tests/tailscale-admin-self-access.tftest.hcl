mock_provider "google" {}
mock_provider "random" {}
mock_provider "tailscale" {}

variables {
  gcp_project_id       = "example-test"
  gcp_region           = "us-central1"
  ubuntu_2404_image    = "ubuntu-2404-noble-amd64-v20260707"
  ops_agent_version    = "test"
  manage_tailscale_acl = true
  devs                 = {}

  toolchain = {
    tailscale_version           = "test"
    docker_ce_version           = "test"
    gh_version                  = "test"
    system_node_version         = "test"
    nvm_version                 = "test"
    nvm_install_sha256          = "0000000000000000000000000000000000000000000000000000000000000000"
    node_version                = "test"
    google_chrome_version       = "test"
    chrome_devtools_mcp_version = "test"
    aws_cli_version             = "test"
    aws_cli_install_sha256      = "1111111111111111111111111111111111111111111111111111111111111111"
    paseo_cli_version           = "0.0.1"
    paseo_cli_tarball_sha256    = "4444444444444444444444444444444444444444444444444444444444444444"
  }

  external_machines = {
    admin-a = "admin-a@example.test"
    admin-b = "admin-b@example.test"
    member  = "member@example.test"
  }

  tailscale_admin_emails        = ["admin-a@example.test", "admin-b@example.test"]
  tailscale_oauth_client_id     = "test"
  tailscale_oauth_client_secret = "test"
  tailscale_tailnet             = "example.test"
  devbox_admins_group           = "devbox-admins@example.test"
}

run "share_one_machine_with_another_developer" {
  command = plan

  variables {
    devs = {
      owner = {
        github_user     = "owner"
        tailscale_email = "owner@example.test"
        machines = {
          primary = { zone = "us-central1-a" }
          shared  = { zone = "us-central1-a", shared_with = ["guest"] }
        }
      }
      guest = {
        github_user     = "guest"
        tailscale_email = "guest@example.test"
        machines        = { primary = { zone = "us-central1-a" } }
      }
    }
  }

  plan_options {
    target = [tailscale_acl.devbox]
  }

  assert {
    condition = [for rule in jsondecode(tailscale_acl.devbox[0].acl).acls : rule.dst if contains(rule.src, "guest@example.test")] == [
      ["tag:devbox-guest:*"], ["tag:devbox-owner-shared:*"]
    ]
    error_message = "The guest must have all-port access only to their own and the explicitly shared machine."
  }

  assert {
    condition = [for rule in jsondecode(tailscale_acl.devbox[0].acl).ssh : rule if rule.dst == ["tag:devbox-owner-shared"]] == [{
      action = "accept"
      src    = ["owner@example.test", "guest@example.test"]
      dst    = ["tag:devbox-owner-shared"]
      users  = ["dev"]
    }] && alltrue([for rule in jsondecode(tailscale_acl.devbox[0].acl).ssh : !contains(rule.src, "guest@example.test") if contains(rule.dst, "tag:devbox-owner")])
    error_message = "The owner and guest must be able to SSH as dev on the shared machine, with the owner's primary machine still private."
  }
}

run "admins_can_reach_only_their_own_user_devices" {
  command = plan

  assert {
    condition = anytrue([
      for rule in jsondecode(output.devbox_acl_json).acls :
      rule == {
        action = "accept"
        src    = ["group:devbox-admins"]
        dst    = ["autogroup:self:*"]
      }
    ])
    error_message = "The rendered ACL must let each devbox admin reach only devices owned by the same Tailscale identity."
  }

  assert {
    condition = length(try(jsondecode(output.devbox_acl_json).tests, [])) == 6 && alltrue([
      for email in ["admin-a@example.test", "admin-b@example.test"] :
      anytrue([
        for test in try(jsondecode(output.devbox_acl_json).tests, []) :
        test == {
          src    = email
          accept = ["${email}:22"]
        }
      ])
    ])
    error_message = "The rendered policy must test that every configured admin can reach their own user-owned devices and no other configured user can."
  }

  assert {
    condition = alltrue(flatten([
      for admin in ["admin-a@example.test", "admin-b@example.test"] : [
        for other in ["admin-a@example.test", "admin-b@example.test", "member@example.test"] :
        anytrue([
          for test in try(jsondecode(output.devbox_acl_json).tests, []) :
          test == {
            src  = other
            deny = ["${admin}:22"]
          }
        ]) if other != admin
      ]
    ]))
    error_message = "The rendered policy must test that each other configured user is denied access to every admin's user-owned devices."
  }
}

run "empty_fleet_has_no_empty_destinations" {
  command = plan

  variables {
    external_machines = {}
  }

  assert {
    condition = alltrue([
      for rule in jsondecode(output.devbox_acl_json).acls : length(rule.dst) > 0
    ])
    error_message = "An empty fleet must not render packet rules with empty destination lists."
  }

  assert {
    condition = alltrue([
      for rule in jsondecode(output.devbox_acl_json).ssh : length(rule.dst) > 0
    ])
    error_message = "An empty fleet must not render SSH rules with empty destination lists."
  }
}

run "egress_proxy_tag_reaches_only_the_internet" {
  command = plan

  assert {
    condition     = jsondecode(output.devbox_acl_json).tagOwners["tag:egress-proxy"] == ["autogroup:admin"]
    error_message = "tag:egress-proxy must be owned by autogroup:admin alone: only an admin's interactive login may join an egress proxy node."
  }

  assert {
    condition = [
      for rule in jsondecode(output.devbox_acl_json).acls : rule
      if contains(rule.src, "tag:egress-proxy")
      ] == [{
        action = "accept"
        src    = ["tag:egress-proxy"]
        dst    = ["autogroup:internet:*"]
    }]
    error_message = "tag:egress-proxy must be the source of exactly one packet rule: exit-node use (autogroup:internet)."
  }

  assert {
    condition = alltrue(concat(
      [for rule in jsondecode(output.devbox_acl_json).acls : !anytrue([for d in rule.dst : startswith(d, "tag:egress-proxy")])],
      [for rule in jsondecode(output.devbox_acl_json).ssh : !contains(rule.src, "tag:egress-proxy") && !contains(rule.dst, "tag:egress-proxy")],
    ))
    error_message = "tag:egress-proxy must not be a packet destination or appear in any SSH rule."
  }
}
