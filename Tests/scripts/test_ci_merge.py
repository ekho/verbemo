import os
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'scripts'))
import ci_merge as ci
sys.path.pop(0)


class MergeTests(unittest.TestCase):
    def test_flutter_is_inert_even_in_mixed_diffs(self):
        flutter = ['flutter_studio/pubspec.yaml', 'flutter_studio/test/app_test.dart']
        self.assertFalse(any(ci.select_checks(flutter).values()))
        self.assertFalse(ci.areas(flutter))
        native = ['Sources/verbemo/Audio/Input.swift']
        self.assertEqual(ci.select_checks(flutter + native), ci.select_checks(native))

    def test_overlap(self):
        audio = ci.areas(['Sources/verbemo/Audio/Input.swift'])
        self.assertTrue(audio & ci.areas(['Sources/verbemo/Transcription/Model.swift']))
        self.assertFalse(audio & ci.areas(['Sources/verbemo/UI/AppearanceController.swift']))
        self.assertFalse(audio & ci.areas(['landing/index.html']))
        self.assertFalse(audio & ci.areas(['windows/src/Example.cs']))
        self.assertTrue(audio & ci.areas(['Package.swift']))
        self.assertTrue(audio & ci.areas(['unknown.config']))

    @patch.dict(os.environ, GITHUB_REPOSITORY='a/b', GITHUB_RUN_ID='1')
    @patch.object(ci.subprocess, 'run')
    @patch.object(ci, 'git', side_effect=['', 'head', '', 'merge', 'base head'])
    @patch.object(ci, 'event_paths', side_effect=[['Sources/verbemo/Audio/File.swift'],
                                                  ['Sources/verbemo/Transcription/File.swift']])
    @patch.object(ci, 'api')
    def test_plan_pins_merge_and_excludes_forks(self, api, paths, git, run):
        api.return_value = [{'head': {'repo': {'full_name': 'fork/b'}}},
                            {'number': 7, 'head': {'sha': 'head', 'repo': {'full_name': 'a/b'}},
                             'base': {'sha': 'base'}}]
        self.assertEqual(ci.plan({}), [dict(number=7, head='head', merge='merge')])
        run.assert_called_once()
        self.assertIn('state=pending', run.call_args.args[0])

    def test_only_success_for_the_exact_tree_and_pr_can_skip(self):
        event = dict(before='base', after='after')
        pr = dict(merged_at='date', base=dict(ref='master'), number=7,
                  merge_commit_sha='after', head=dict(sha='head'))
        status = dict(context='Verbemo integration', state='success',
                      description='PR 7 tree tree', target_url='url/12')
        run = dict(html_url='url/12', conclusion='success', path='.github/workflows/ci.yml',
                   event='pull_request', head_sha='head')

        def check(pulls=None, receipt=status, workflow=run, parent='base'):
            with patch.object(ci, 'git', side_effect=[parent, 'tree']), patch.object(
                    ci, 'api', side_effect=[[pr] if pulls is None else pulls, dict(statuses=[receipt]), workflow]):
                return ci.verified(event)

        self.assertTrue(check())
        self.assertTrue(check(workflow=dict(run, event='push', head_branch='master',
                                            path='.github/workflows/recheck.yml')))
        self.assertFalse(check(pulls=[]))
        self.assertFalse(check(parent='mixed-push'))
        self.assertFalse(check(receipt=dict(status, description='PR 7 tree stale')))
        self.assertFalse(check(receipt=dict(status, state='pending')))
        self.assertFalse(check(workflow=dict(run, conclusion='failure')))
        self.assertFalse(check(workflow=dict(run, head_sha='old')))
        self.assertFalse(check(workflow=dict(run, path='other.yml')))
