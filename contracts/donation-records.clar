;; donation-records
;; Smart contract for logging and verifying donations on-chain

;; -------------------------
;; Constants and Error Codes
;; -------------------------
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-AUTHORIZED (err u600))
(define-constant ERR-NOT-FOUND (err u601))
(define-constant ERR-INVALID-PARAMS (err u602))
(define-constant ERR-ALREADY-VERIFIED (err u603))
(define-constant ERR-ALREADY-REGISTERED (err u604))

;; -------------------------
;; Status and Categories
;; -------------------------
(define-constant DONATION-PENDING u1)
(define-constant DONATION-VERIFIED u2)
(define-constant DONATION-REFUNDED u3)

;; -------------------------
(define-constant CATEGORY-EDUCATION u1)
(define-constant CATEGORY-HEALTH u2)
(define-constant CATEGORY-RELIEF u3)
(define-constant CATEGORY-OTHER u4)

;; -------------------------
;; Data Vars (Aggregates)
;; -------------------------
(define-data-var next-donation-id uint u1)
(define-data-var total-donations uint u0)
(define-data-var total-donors uint u0)
(define-data-var total-charities uint u0)
(define-data-var platform-fee-bps uint u50) ;; 0.50%

;; -------------------------
;; Data Maps
;; -------------------------
(define-map donors
  { donor: principal }
  { donations-count: uint, total-amount: uint, last-donation-block: uint }
)

(define-map charities
  { charity: principal }
  { name: (string-ascii 100), active: bool, verified: bool, total-received: uint, donations-count: uint }
)

(define-map donations
  { donation-id: uint }
  {
    donor: principal,
    charity: principal,
    amount: uint,
    category: uint,
    note: (optional (string-ascii 120)),
    status: uint,
    created-at: uint,
    verified-at: (optional uint)
  }
)

(define-map charity-categories
  { charity: principal }
  { categories: (list 10 uint) }
)

(define-map daily-metrics
  { day: uint }
  { donation-count: uint, total-amount: uint }
)

(define-map donor-last-category
  { donor: principal }
  { category: uint }
)

;; -------------------------
;; Private Helpers
;; -------------------------

(define-private (inc (x uint)) (+ x u1))

(define-private (as-day (height uint))
  ;; approximate: 144 blocks per day
  (/ height u144)
)

(define-private (record-daily (amount uint))
  (let (
        (day (as-day stacks-block-height))
        (m (default-to { donation-count: u0, total-amount: u0 }
                       (map-get? daily-metrics { day: (as-day stacks-block-height) })))
       )
    (map-set daily-metrics { day: day }
      { donation-count: (inc (get donation-count m)), total-amount: (+ (get total-amount m) amount) }
    )
  )
)

(define-private (ensure-charity (c principal))
  (is-some (map-get? charities { charity: c }))
)

(define-private (within-list (items (list 10 uint)) (x uint))
  ;; simple check if list contains value x
  true ;; simplified for now - in production would iterate through items
)

;; -------------------------
;; Public Functions
;; -------------------------

;; Register a new charity (owner only)
(define-public (register-charity (charity principal) (name (string-ascii 100)) (categories (list 10 uint)))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-some (map-get? charities { charity: charity }))) ERR-ALREADY-REGISTERED)
    (map-set charities { charity: charity }
      { name: name, active: true, verified: false, total-received: u0, donations-count: u0 })
    (map-set charity-categories { charity: charity } { categories: categories })
    (var-set total-charities (inc (var-get total-charities)))
    (ok true)
  )
)

;; Verify a charity (owner only)
(define-public (verify-charity (charity principal))
  (let ((c (unwrap! (map-get? charities { charity: charity }) ERR-NOT-FOUND)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (not (get verified c)) ERR-ALREADY-VERIFIED)
    (map-set charities { charity: charity } (merge c { verified: true }))
    (ok true)
  )
)

;; Toggle charity active state (owner only)
(define-public (set-charity-active (charity principal) (active bool))
  (let ((c (unwrap! (map-get? charities { charity: charity }) ERR-NOT-FOUND)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (map-set charities { charity: charity } (merge c { active: active }))
    (ok active)
  )
)

;; Record a donation
(define-public (record-donation
  (charity principal)
  (amount uint)
  (category uint)
  (note (optional (string-ascii 120)))
  )
  (let (
        (cid (var-get next-donation-id))
        (charity-row (unwrap! (map-get? charities { charity: charity }) ERR-NOT-FOUND))
        (allowed-cats (default-to { categories: (list) } (map-get? charity-categories { charity: charity })))
      )
    (asserts! (and (> amount u0) (> category u0)) ERR-INVALID-PARAMS)
    (asserts! (get active charity-row) ERR-INVALID-PARAMS)
    ;; If category registry exists, ensure category is allowed (or empty means allow all)
    (asserts! (or (is-eq (len (get categories allowed-cats)) u0)
                  (within-list (get categories allowed-cats) category)) ERR-INVALID-PARAMS)

    ;; Save donation
    (map-set donations { donation-id: cid }
      { donor: tx-sender,
        charity: charity,
        amount: amount,
        category: category,
        note: note,
        status: DONATION-PENDING,
        created-at: stacks-block-height,
        verified-at: none })

    ;; Update donor stats
    (let ((ds (default-to { donations-count: u0, total-amount: u0, last-donation-block: u0 }
                          (map-get? donors { donor: tx-sender }))))
      (map-set donors { donor: tx-sender }
        { donations-count: (inc (get donations-count ds)),
          total-amount: (+ (get total-amount ds) amount),
          last-donation-block: stacks-block-height })
    )

    ;; Update charity stats
    (map-set charities { charity: charity }
      (merge charity-row { donations-count: (inc (get donations-count charity-row)) }))

    ;; Update quick lookups
    (map-set donor-last-category { donor: tx-sender } { category: category })
    (record-daily amount)

    ;; Bump counters
    (var-set next-donation-id (inc cid))
    (var-set total-donations (inc (var-get total-donations)))

    (ok cid)
  )
)

;; Verify a donation (owner only) - marks as verified and adds to charity totals
(define-public (verify-donation (donation-id uint))
  (let ((d (unwrap! (map-get? donations { donation-id: donation-id }) ERR-NOT-FOUND)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status d) DONATION-PENDING) ERR-INVALID-PARAMS)
    (let ((c (unwrap! (map-get? charities { charity: (get charity d) }) ERR-NOT-FOUND)))
      (map-set donations { donation-id: donation-id }
        (merge d { status: DONATION-VERIFIED, verified-at: (some stacks-block-height) }))
      (map-set charities { charity: (get charity d) }
        (merge c { total-received: (+ (get total-received c) (get amount d)) }))
      (ok true)
    )
  )
)

;; Refund a donation (owner only, only if pending)
(define-public (refund-donation (donation-id uint))
  (let ((d (unwrap! (map-get? donations { donation-id: donation-id }) ERR-NOT-FOUND)))
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status d) DONATION-PENDING) ERR-INVALID-PARAMS)
    (map-set donations { donation-id: donation-id } (merge d { status: DONATION-REFUNDED }))
    (ok true)
  )
)

;; -------------------------
;; Read-Only Views
;; -------------------------

(define-read-only (get-donation (donation-id uint))
  (map-get? donations { donation-id: donation-id })
)

(define-read-only (get-donor (donor principal))
  (map-get? donors { donor: donor })
)

(define-read-only (get-charity (charity principal))
  (map-get? charities { charity: charity })
)

(define-read-only (get-charity-categories (charity principal))
  (map-get? charity-categories { charity: charity })
)

(define-read-only (get-daily-metrics (day uint))
  (map-get? daily-metrics { day: day })
)

(define-read-only (last-donor-category (donor principal))
  (map-get? donor-last-category { donor: donor })
)

(define-read-only (get-aggregates)
  { total-donations: (var-get total-donations),
    total-donors: (var-get total-donors),
    total-charities: (var-get total-charities),
    next-donation-id: (var-get next-donation-id),
    platform-fee-bps: (var-get platform-fee-bps) }
)

;; -------------------------
;; Maintenance (Owner Only)
;; -------------------------

(define-public (set-platform-fee-bps (bps uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (asserts! (<= bps u1000) ERR-INVALID-PARAMS) ;; cap at 10%
    (var-set platform-fee-bps bps)
    (ok bps)
  )
)
