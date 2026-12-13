@harness
Feature: The v26 evidence chain

  Scenario: Every parity feature cites the v26 evidence
    When the evidence lint runs
    Then every parity feature and dossier cites an extract under evidence/crs-v26

  Scenario: An unpinned extract fails (fail closed)
    Given an extract under evidence/crs-v26 whose checksum is not in evidence.lock.json
    When evidence_lock_test.rb runs
    Then it fails naming the extract