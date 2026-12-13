"""Write per-host playbook results for Alloy's Prometheus textfile collector."""

import hashlib
import os
import time
from pathlib import Path
from tempfile import NamedTemporaryFile

from ansible.plugins.callback import CallbackBase


def label(value):
    return str(value).replace("\\", "\\\\").replace("\n", "\\n").replace('"', '\\"')


class CallbackModule(CallbackBase):
    CALLBACK_VERSION = 2.0
    CALLBACK_TYPE = "notification"
    CALLBACK_NAME = "deploy_metrics"
    CALLBACK_NEEDS_ENABLED = True

    def __init__(self):
        super().__init__()
        self.directory = os.environ.get("HOMELAB_DEPLOY_METRICS_DIR")
        self.hosts = {}

    def v2_playbook_on_start(self, playbook):
        path = Path(playbook._file_name).resolve()
        root = Path(__file__).resolve().parent.parent
        self.playbook = str(path.relative_to(root)) if path.is_relative_to(root) else path.name

    def v2_runner_on_start(self, host, task):
        if self.directory:
            name = host.get_name()
            self.hosts[name] = host.get_vars().get("friendly_name", name)

    def v2_playbook_on_stats(self, stats):
        if not self.directory:
            return

        completed = int(time.time())
        for name in sorted(stats.processed):
            result = stats.summarize(name)
            status = 2 if result["unreachable"] else int(not result["failures"])
            host = self.hosts.get(name, name)
            labels = (
                f'playbook="{label(self.playbook)}",inventory_host="{label(name)}",'
                f'ansible_target_host="{label(host)}"'
            )
            key = hashlib.sha256(f"{self.playbook}\0{name}".encode()).hexdigest()
            path = Path(self.directory) / f"ansible-deploy-{key}.prom"
            try:
                self.write_result(path, labels, status, completed)
            except OSError as error:
                self._display.warning(f"Could not write Ansible deploy metrics: {error}")

    def write_result(self, path, labels, status, completed):
        with NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as file:
            temporary = Path(file.name)
            try:
                file.write(
                    "# TYPE ansible_deploy_last_run_status gauge\n"
                    f"ansible_deploy_last_run_status{{{labels}}} {status}\n"
                    "# TYPE ansible_deploy_last_run_timestamp_seconds gauge\n"
                    f"ansible_deploy_last_run_timestamp_seconds{{{labels}}} {completed}\n"
                )
                file.close()
                temporary.chmod(0o644)
                temporary.replace(path)
            finally:
                temporary.unlink(missing_ok=True)
