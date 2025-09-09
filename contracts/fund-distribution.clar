;; fund-distribution
;; Smart contract to automate allocation of donated funds

;; -------------------------
;; Constants & Errors
;; -------------------------
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u700))
(define-constant ERR-NOT-FOUND (err u701))
(define-constant ERR-INVALID-PARAMS (err u702))
(define-constant ERR-ALREADY-FINALIZED (err u703))
(define-constant ERR-NO-QUORUM (err u704))

;; -------------------------
;; Data Vars
;; -------------------------
(define-data-var next-plan-id uint u1)
(define-data-var approval-quorum uint u2)   ;; default: 2 approvals
(define-data-var total-plans uint u0)
(define-data-var total-distributions uint u0)
(define-data-var paused bool false)

;; -------------------------
;; Data Maps
;; -------------------------

(define-map allocation-plans
  { plan-id: uint }
  {
    created-by: principal,
    title: (string-ascii 100),
    description: (string-ascii 200),
    total-amount: uint,
    created-at: uint,
    finalized: bool
  }
)

(define-map plan-allocations
  { plan-id: uint, line-item: uint }
  { beneficiary: principal, amount: uint, category: (string-ascii 40) }
)

(define-map approvals
  { plan-id: uint, approver: principal }
  { approved: bool, block: uint }
)

(define-map beneficiaries
  { beneficiary: principal }
  { active: bool, total-received: uint, distributions: uint }
)

(define-map distributions
  { distribution-id: uint }
  { plan-id: uint, line-item: uint, beneficiary: principal, amount: uint, block: uint }
)

(define-data-var next-distribution-id uint u1)

;; -------------------------
;; Private Helpers
;; -------------------------

(define-private (inc (x uint)) (+ x u1))

(define-private (count-approvals (plan-id uint))
  ;; naive: iterate through up to 5 well-known approvers
  (let (
        (a1 (map-get? approvals { plan-id: plan-id, approver: 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM }))
        (a2 (map-get? approvals { plan-id: plan-id, approver: 'ST2CY5V39NHDPWSXMW9QDT3HC3GD6Q6XX4CFRK9AG }))
        (a3 (map-get? approvals { plan-id: plan-id, approver: 'ST2JHG361ZXG51QTKY2NQCVBPPRRE2KZB1HR05NNC }))
        (a4 (map-get? approvals { plan-id: plan-id, approver: 'ST2NEB84ASENDXKYGJPQW86YXQCEFEX2ZQPG87ND }))
        (a5 (map-get? approvals { plan-id: plan-id, approver: 'ST2REHHS5J3CERCRBEPMGH7921Q6PYKAADT7JP2VB }))
      )
    (+
      (if (is-some a1) (if (default-to false (get approved a1)) u1 u0) u0)
      (+ (if (is-some a2) (if (default-to false (get approved a2)) u1 u0) u0)
         (+ (if (is-some a3) (if (default-to false (get approved a3)) u1 u0) u0)
            (+ (if (is-some a4) (if (default-to false (get approved a4)) u1 u0) u0)
               (if (is-some a5) (if (default-to false (get approved a5)) u1 u0) u0)
            )
         )
      )
    )
  )
)

(define-private (is-paused) (var-get paused))

;; -------------------------
;; Public API
;; -------------------------

;; Register a beneficiary (owner only)
(define-public (register-beneficiary (b principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set beneficiaries { beneficiary: b } { active: true, total-received: u0, distributions: u0 })
    (ok true)
  )
)

;; Pause/unpause contract (owner only)
(define-public (set-paused (p bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set paused p)
    (ok p)
  )
)

;; Update approval quorum (owner only)
(define-public (set-approval-quorum (q uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (and (> q u0) (<= q u10)) ERR-INVALID-PARAMS)
    (var-set approval-quorum q)
    (ok q)
  )
)

;; Create an allocation plan
(define-public (create-plan (title (string-ascii 100)) (description (string-ascii 200)) (total-amount uint))
  (let ((pid (var-get next-plan-id)))
    (asserts! (not (is-paused)) ERR-INVALID-PARAMS)
    (asserts! (> total-amount u0) ERR-INVALID-PARAMS)
    (map-set allocation-plans { plan-id: pid }
      { created-by: tx-sender, title: title, description: description, total-amount: total-amount, created-at: stacks-block-height, finalized: false })
    (var-set next-plan-id (inc pid))
    (var-set total-plans (inc (var-get total-plans)))
    (ok pid)
  )
)

;; Add a line-item allocation to a plan
(define-public (add-allocation (plan-id uint) (line-item uint) (beneficiary principal) (amount uint) (category (string-ascii 40)))
  (begin
    (asserts! (not (is-paused)) ERR-INVALID-PARAMS)
    (asserts! (> amount u0) ERR-INVALID-PARAMS)
    (let ((p (unwrap! (map-get? allocation-plans { plan-id: plan-id }) ERR-NOT-FOUND)))
      (asserts! (is-eq tx-sender (get created-by p)) ERR-NOT-AUTHORIZED)
      (asserts! (not (get finalized p)) ERR-ALREADY-FINALIZED)
      (map-set plan-allocations { plan-id: plan-id, line-item: line-item }
        { beneficiary: beneficiary, amount: amount, category: category })
      (ok true)
    )
  )
)

;; Approve a plan (by a pre-specified approver principal)
(define-public (approve-plan (plan-id uint))
  (let ((p (unwrap! (map-get? allocation-plans { plan-id: plan-id }) ERR-NOT-FOUND)))
    (asserts! (not (get finalized p)) ERR-ALREADY-FINALIZED)
    (map-set approvals { plan-id: plan-id, approver: tx-sender } { approved: true, block: stacks-block-height })
    (ok (count-approvals plan-id))
  )
)

;; Finalize a plan once quorum is met (creator only)
(define-public (finalize-plan (plan-id uint))
  (let ((p (unwrap! (map-get? allocation-plans { plan-id: plan-id }) ERR-NOT-FOUND)))
    (asserts! (is-eq tx-sender (get created-by p)) ERR-NOT-AUTHORIZED)
    (asserts! (not (get finalized p)) ERR-ALREADY-FINALIZED)
    (let ((count (count-approvals plan-id)))
      (asserts! (>= count (var-get approval-quorum)) ERR-NO-QUORUM)
      (map-set allocation-plans { plan-id: plan-id } (merge p { finalized: true }))
      (ok true)
    )
  )
)

;; Execute a distribution for a given line item (can be called by anyone once finalized)
(define-public (execute-distribution (plan-id uint) (line-item uint))
  (let (
        (p (unwrap! (map-get? allocation-plans { plan-id: plan-id }) ERR-NOT-FOUND))
        (li (unwrap! (map-get? plan-allocations { plan-id: plan-id, line-item: line-item }) ERR-NOT-FOUND))
        (did (var-get next-distribution-id))
      )
    (asserts! (get finalized p) ERR-INVALID-PARAMS)
    ;; Record distribution
    (map-set distributions { distribution-id: did }
      { plan-id: plan-id, line-item: line-item, beneficiary: (get beneficiary li), amount: (get amount li), block: stacks-block-height })
    ;; Update beneficiary stats
    (let ((bs (default-to { active: true, total-received: u0, distributions: u0 } (map-get? beneficiaries { beneficiary: (get beneficiary li) }))) )
      (map-set beneficiaries { beneficiary: (get beneficiary li) }
        { active: (get active bs), total-received: (+ (get total-received bs) (get amount li)), distributions: (inc (get distributions bs)) }
      )
    )
    (var-set next-distribution-id (inc did))
    (var-set total-distributions (inc (var-get total-distributions)))
    (ok did)
  )
)

;; -------------------------
;; Read-Only Views
;; -------------------------

(define-read-only (get-plan (plan-id uint))
  (map-get? allocation-plans { plan-id: plan-id })
)

(define-read-only (get-allocation (plan-id uint) (line-item uint))
  (map-get? plan-allocations { plan-id: plan-id, line-item: line-item })
)

(define-read-only (get-approval (plan-id uint) (approver principal))
  (map-get? approvals { plan-id: plan-id, approver: approver })
)

(define-read-only (get-beneficiary (b principal))
  (map-get? beneficiaries { beneficiary: b })
)

(define-read-only (get-distribution (distribution-id uint))
  (map-get? distributions { distribution-id: distribution-id })
)

(define-read-only (get-aggregates)
  {
    next-plan-id: (var-get next-plan-id),
    approval-quorum: (var-get approval-quorum),
    total-plans: (var-get total-plans),
    total-distributions: (var-get total-distributions),
    paused: (var-get paused),
    next-distribution-id: (var-get next-distribution-id)
  }
)
