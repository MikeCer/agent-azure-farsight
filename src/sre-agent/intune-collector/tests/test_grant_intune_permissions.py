import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "grant-intune-permissions.sh"
GRAPH_APP_ID = "00000003-0000-0000-c000-000000000000"
SCRIPTS_ROLE_ID = "c7a5be92-2b3d-4540-8a67-c96dcaae8b43"
SCRIPTS_PERMISSION = "DeviceManagementScripts.Read.All"
OTHER_PERMISSIONS = (
    "DeviceManagementManagedDevices.Read.All",
    "DeviceManagementConfiguration.Read.All",
    "DeviceManagementApps.Read.All",
    "DeviceManagementServiceConfig.Read.All",
    "User.Read.All",
    "Directory.Read.All",
)

AZ_STUB = r"""#!/usr/bin/env python3
import json
import os
import sys

args = sys.argv[1:]

def option(name):
    return args[args.index(name) + 1]

if args[:3] == ["ad", "sp", "show"]:
    principal = option("--id")
    query = option("--query")
    if principal == os.environ["FAKE_GRAPH_APP_ID"] and query == "appRoles":
        print(os.environ["FAKE_GRAPH_ROLES"])
    elif principal == os.environ["FAKE_GRAPH_APP_ID"] and query == "id":
        print("graph-service-principal")
    elif query == "id":
        print(json.loads(os.environ["FAKE_IDENTITIES"])[principal])
    else:
        raise ValueError(f"Unexpected az command: {args}")
elif args[:2] == ["account", "get-access-token"]:
    print("valid")
elif args[:1] == ["rest"] and option("--method").lower() == "get":
    if os.environ["FAKE_ROLE_ID"] not in option("--query") or os.environ["FAKE_ROLE_EXISTS"] == "1":
        print("existing-assignment")
elif args[:1] == ["rest"] and option("--method").lower() == "post":
    with open(os.environ["FAKE_POSTS"], "a", encoding="utf-8") as posts:
        json.dump({"url": option("--url"), "body": json.loads(option("--body"))}, posts)
        posts.write("\n")
    print("{}")
else:
    raise ValueError(f"Unexpected az command: {args}")
"""


class GrantIntunePermissionsTests(unittest.TestCase):
    def run_script(self, client_id, *, role_exists=False, role_available=True):
        identities = {"client-one": "principal-one", "client-two": "principal-two"}
        roles = [{"value": value, "id": f"existing-role-{index}"} for index, value in enumerate(OTHER_PERMISSIONS)]
        if role_available:
            roles.append({"value": SCRIPTS_PERMISSION, "id": SCRIPTS_ROLE_ID})

        with tempfile.TemporaryDirectory() as tmp:
            fake_az = Path(tmp) / "az"
            fake_az.write_text(AZ_STUB, encoding="utf-8")
            fake_az.chmod(0o755)
            posts_path = Path(tmp) / "posts.jsonl"
            env = os.environ.copy()
            env.update(
                PATH=f"{tmp}{os.pathsep}{env['PATH']}",
                MI_CLIENT_ID=client_id,
                FAKE_GRAPH_APP_ID=GRAPH_APP_ID,
                FAKE_GRAPH_ROLES=json.dumps(roles),
                FAKE_IDENTITIES=json.dumps(identities),
                FAKE_ROLE_ID=SCRIPTS_ROLE_ID,
                FAKE_ROLE_EXISTS="1" if role_exists else "0",
                FAKE_POSTS=str(posts_path),
            )
            result = subprocess.run(
                ["bash", str(SCRIPT)], capture_output=True, text=True, env=env, timeout=30
            )
            posts = (
                [json.loads(line) for line in posts_path.read_text(encoding="utf-8").splitlines()]
                if posts_path.exists()
                else []
            )
            return result, posts

    def test_grants_scripts_permission_to_each_selected_identity(self):
        for client_id, principal_id in (("client-one", "principal-one"), ("client-two", "principal-two")):
            with self.subTest(client_id=client_id):
                result, posts = self.run_script(client_id)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(
                    posts,
                    [{
                        "url": f"https://graph.microsoft.com/v1.0/servicePrincipals/{principal_id}/appRoleAssignments",
                        "body": {
                            "principalId": principal_id,
                            "resourceId": "graph-service-principal",
                            "appRoleId": SCRIPTS_ROLE_ID,
                        },
                    }],
                )

    def test_skips_existing_scripts_permission(self):
        result, posts = self.run_script("client-one", role_exists=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"Processing permission: {SCRIPTS_PERMISSION}", result.stdout)
        self.assertEqual(posts, [])

    def test_fails_when_scripts_role_is_not_available(self):
        result, posts = self.run_script("client-one", role_available=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(f"Permission '{SCRIPTS_PERMISSION}' not found", result.stderr)
        self.assertEqual(posts, [])


if __name__ == "__main__":
    unittest.main()
