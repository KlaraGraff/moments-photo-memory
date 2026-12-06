"""Tests of the privacy check's rule on what may leave the device: an image
goes into a language-model request only from the files it lists."""
from pathlib import Path
import sys
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))

import check_privacy  # noqa: E402

RULE = 'image-to-ai-outside-allowed-flows'
SENDER = 'macos/Sources/Moments/Example/CoverAI.swift'


class ImageSendersTest(unittest.TestCase):
    def errors(self, name, text):
        return check_privacy.inspect(name, text.encode())

    def test_an_anthropic_image_block_outside_the_list_fails(self):
        text = 'let block: [String: Any] = ["type": "image", "source": source]\n'
        self.assertIn(RULE, self.errors(SENDER, text))

    def test_an_openai_image_part_outside_the_list_fails(self):
        text = 'let part: [String: Any] = ["type": "image_url", "image_url": ["url": url]]\n'
        self.assertIn(RULE, self.errors(SENDER, text))

    def test_a_media_type_outside_the_list_fails(self):
        text = 'let source = ["type": "base64", "media_type": "image/jpeg", "data": data]\n'
        self.assertIn(RULE, self.errors(SENDER, text))

    def test_a_listed_file_may_send_images(self):
        text = 'let block: [String: Any] = ["type": "image", "source": source]\n'
        with mock.patch.object(check_privacy, 'IMAGE_SENDERS', {SENDER}):
            self.assertNotIn(RULE, self.errors(SENDER, text))

    def test_text_requests_and_other_files_pass(self):
        text = 'let body: [String: Any] = ["messages": [["role": "user", "content": prompt]]]\n'
        self.assertNotIn(RULE, self.errors(SENDER, text))
        # The rule is about app code; a document may describe the payload.
        self.assertNotIn(RULE, self.errors('docs/design/ui.md', '"type": "image"\n'))

    def test_the_repository_passes(self):
        _, failures = check_privacy.scan()
        self.assertEqual([], [f for f in failures if f['rule'] == RULE])


if __name__ == '__main__':
    unittest.main()
