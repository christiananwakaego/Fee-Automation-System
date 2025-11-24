;; Adaptive Fee Management Smart Contract
;; Implements an intelligent fee system that automatically adjusts transaction fees
;; based on network activity patterns, transaction volumes, and user participation levels.
;; Features include volume-based discount tiers, automated fee recalibration, and
;; comprehensive transaction tracking for network analytics.

;; Error codes for contract operations
(define-constant ERR-UNAUTHORIZED-ACCESS (err u100))
(define-constant ERR-INVALID-FEE-VALUE (err u101))
(define-constant ERR-INVALID-MULTIPLIER-VALUE (err u102))
(define-constant ERR-INVALID-BOUNDARY-VALUES (err u103))
(define-constant ERR-INSUFFICIENT-BALANCE (err u104))
(define-constant ERR-INVALID-ADJUSTMENT-PERIOD (err u105))
(define-constant ERR-CALCULATION-OVERFLOW (err u106))
(define-constant ERR-ZERO-TRANSACTION-VOLUME (err u107))
(define-constant ERR-INVALID-PERCENTAGE-VALUE (err u108))

;; Contract administrator address
(define-constant contract-administrator tx-sender)

;; Core fee configuration stored as basis points (100 basis points = 1%)
(define-data-var baseline-fee-rate uint u100)
(define-data-var minimum-fee-threshold uint u10)
(define-data-var maximum-fee-ceiling uint u500)
(define-data-var fee-adjustment-rate uint u50)

;; Network activity metrics for dynamic fee calculation
(define-data-var cumulative-transaction-volume uint u0)
(define-data-var total-transaction-count uint u0)
(define-data-var last-fee-adjustment-height uint u0)
(define-data-var blocks-between-adjustments uint u144)

;; Record tracking identifiers
(define-data-var transaction-record-id uint u0)
(define-data-var fee-adjustment-record-id uint u0)

;; Volume-based discount tier configuration mapping
(define-map discount-tier-config
  uint
  {
    required-volume-threshold: uint,
    discount-rate-percentage: uint
  }
)

;; Individual user transaction volume tracking
(define-map user-transaction-metrics
  principal
  {
    accumulated-volume: uint,
    most-recent-transaction-height: uint
  }
)

;; Historical transaction records for auditing and analysis
(define-map historical-transaction-records
  uint
  {
    transaction-initiator: principal,
    transaction-amount: uint,
    applied-fee-amount: uint,
    transaction-block-height: uint
  }
)

;; Fee adjustment event log for tracking rate changes
(define-map fee-adjustment-event-log
  uint
  {
    previous-fee-rate: uint,
    updated-fee-rate: uint,
    triggering-volume-amount: uint,
    adjustment-block-height: uint
  }
)

;; Initialize the three-tier volume discount structure
(map-set discount-tier-config u1 { required-volume-threshold: u1000000, discount-rate-percentage: u500 })
(map-set discount-tier-config u2 { required-volume-threshold: u5000000, discount-rate-percentage: u1000 })
(map-set discount-tier-config u3 { required-volume-threshold: u10000000, discount-rate-percentage: u1500 })

;; Retrieve the current baseline fee rate in basis points
(define-read-only (get-current-baseline-fee)
  (ok (var-get baseline-fee-rate))
)

;; Retrieve the configured minimum and maximum fee boundaries
(define-read-only (get-configured-fee-boundaries)
  (ok {
    minimum-threshold: (var-get minimum-fee-threshold),
    maximum-ceiling: (var-get maximum-fee-ceiling)
  })
)

;; Retrieve fee adjustment mechanism parameters
(define-read-only (get-fee-adjustment-configuration)
  (ok {
    adjustment-rate: (var-get fee-adjustment-rate),
    adjustment-interval-blocks: (var-get blocks-between-adjustments),
    last-adjustment-block: (var-get last-fee-adjustment-height)
  })
)

;; Retrieve aggregate network activity statistics
(define-read-only (get-aggregate-network-statistics)
  (ok {
    total-volume: (var-get cumulative-transaction-volume),
    total-transactions: (var-get total-transaction-count)
  })
)

;; Retrieve transaction metrics for a specific user
(define-read-only (get-user-transaction-metrics (user-address principal))
  (ok (default-to 
    { accumulated-volume: u0, most-recent-transaction-height: u0 }
    (map-get? user-transaction-metrics user-address)
  ))
)

;; Retrieve discount tier configuration by tier identifier
(define-read-only (get-discount-tier-configuration (tier-identifier uint))
  (ok (map-get? discount-tier-config tier-identifier))
)

;; Retrieve specific transaction record from history
(define-read-only (get-historical-transaction-record (record-identifier uint))
  (ok (map-get? historical-transaction-records record-identifier))
)

;; Retrieve specific fee adjustment event from log
(define-read-only (get-fee-adjustment-event (event-identifier uint))
  (ok (map-get? fee-adjustment-event-log event-identifier))
)

;; Determine if sufficient blocks have passed to trigger fee adjustment
(define-read-only (is-fee-adjustment-required)
  (let
    (
      (blocks-elapsed (- block-height (var-get last-fee-adjustment-height)))
      (required-interval (var-get blocks-between-adjustments))
    )
    (ok (>= blocks-elapsed required-interval))
  )
)

;; Calculate the applicable discount percentage based on user's total volume
(define-read-only (calculate-volume-based-discount (user-total-volume uint))
  (if (>= user-total-volume u10000000)
    u1500
    (if (>= user-total-volume u5000000)
      u1000
      (if (>= user-total-volume u1000000)
        u500
        u0
      )
    )
  )
)

;; Calculate the total fee for a transaction including volume discounts
(define-read-only (compute-transaction-fee (transaction-amount uint) (user-address principal))
  (let
    (
      (active-fee-rate (var-get baseline-fee-rate))
      (user-metrics (default-to 
        { accumulated-volume: u0, most-recent-transaction-height: u0 }
        (map-get? user-transaction-metrics user-address)
      ))
      (applicable-discount (calculate-volume-based-discount (get accumulated-volume user-metrics)))
      (base-fee-amount (/ (* transaction-amount active-fee-rate) u10000))
      (discount-amount (/ (* base-fee-amount applicable-discount) u10000))
      (final-fee-amount (- base-fee-amount discount-amount))
    )
    (ok final-fee-amount)
  )
)

;; Apply bounds checking and update the baseline fee rate
(define-private (apply-bounded-fee-update (proposed-fee-rate uint))
  (let
    (
      (lower-boundary (var-get minimum-fee-threshold))
      (upper-boundary (var-get maximum-fee-ceiling))
      (constrained-fee-rate (if (< proposed-fee-rate lower-boundary)
        lower-boundary
        (if (> proposed-fee-rate upper-boundary)
          upper-boundary
          proposed-fee-rate
        )
      ))
    )
    (var-set baseline-fee-rate constrained-fee-rate)
    constrained-fee-rate
  )
)

;; Compute new fee rate based on average transaction size and network activity
(define-private (compute-dynamically-adjusted-fee)
  (let
    (
      (current-fee-rate (var-get baseline-fee-rate))
      (network-volume (var-get cumulative-transaction-volume))
      (network-tx-count (var-get total-transaction-count))
      (adjustment-multiplier (var-get fee-adjustment-rate))
    )
    (if (is-eq network-tx-count u0)
      current-fee-rate
      (let
        (
          (average-transaction-size (/ network-volume network-tx-count))
          (rate-adjustment (/ (* current-fee-rate adjustment-multiplier) u10000))
          (should-increase-fee (> average-transaction-size u100000))
          (adjusted-fee-rate (if should-increase-fee
            (+ current-fee-rate rate-adjustment)
            (if (> current-fee-rate rate-adjustment)
              (- current-fee-rate rate-adjustment)
              current-fee-rate
            )
          ))
        )
        adjusted-fee-rate
      )
    )
  )
)

;; Store transaction details in historical records
(define-private (store-transaction-record (user-address principal) (transaction-amount uint) (charged-fee uint))
  (let
    (
      (new-record-id (+ (var-get transaction-record-id) u1))
    )
    (begin
      (map-set historical-transaction-records new-record-id {
        transaction-initiator: user-address,
        transaction-amount: transaction-amount,
        applied-fee-amount: charged-fee,
        transaction-block-height: block-height
      })
      (var-set transaction-record-id new-record-id)
      new-record-id
    )
  )
)

;; Store fee adjustment event in the event log
(define-private (store-fee-adjustment-event (old-rate uint) (new-rate uint))
  (let
    (
      (new-event-id (+ (var-get fee-adjustment-record-id) u1))
    )
    (begin
      (map-set fee-adjustment-event-log new-event-id {
        previous-fee-rate: old-rate,
        updated-fee-rate: new-rate,
        triggering-volume-amount: (var-get cumulative-transaction-volume),
        adjustment-block-height: block-height
      })
      (var-set fee-adjustment-record-id new-event-id)
      new-event-id
    )
  )
)

;; Process a transaction with dynamically calculated fee
(define-public (execute-transaction-with-fee (transaction-amount uint))
  (let
    (
      (initiating-user tx-sender)
      (calculated-fee (unwrap! (compute-transaction-fee transaction-amount initiating-user) ERR-CALCULATION-OVERFLOW))
      (current-user-metrics (default-to 
        { accumulated-volume: u0, most-recent-transaction-height: u0 }
        (map-get? user-transaction-metrics initiating-user)
      ))
      (updated-user-volume (+ (get accumulated-volume current-user-metrics) transaction-amount))
      (record-id (store-transaction-record initiating-user transaction-amount calculated-fee))
    )
    (asserts! (> transaction-amount u0) ERR-ZERO-TRANSACTION-VOLUME)
    (map-set user-transaction-metrics initiating-user {
      accumulated-volume: updated-user-volume,
      most-recent-transaction-height: block-height
    })
    (var-set cumulative-transaction-volume (+ (var-get cumulative-transaction-volume) transaction-amount))
    (var-set total-transaction-count (+ (var-get total-transaction-count) u1))
    (ok {
      transaction-amount: transaction-amount,
      fee-charged: calculated-fee,
      total-cost: (+ transaction-amount calculated-fee)
    })
  )
)

;; Execute automatic fee adjustment based on network metrics
(define-public (execute-automatic-fee-adjustment)
  (let
    (
      (blocks-since-last-adjustment (- block-height (var-get last-fee-adjustment-height)))
      (required-block-interval (var-get blocks-between-adjustments))
      (previous-fee-rate (var-get baseline-fee-rate))
      (calculated-new-rate (compute-dynamically-adjusted-fee))
    )
    (asserts! (>= blocks-since-last-adjustment required-block-interval) ERR-INVALID-ADJUSTMENT-PERIOD)
    (apply-bounded-fee-update calculated-new-rate)
    (var-set last-fee-adjustment-height block-height)
    (store-fee-adjustment-event previous-fee-rate calculated-new-rate)
    (ok {
      previous-rate: previous-fee-rate,
      new-rate: calculated-new-rate,
      adjustment-block: block-height
    })
  )
)

;; Administrative function to manually set the baseline fee rate
(define-public (admin-set-baseline-fee (new-fee-rate uint))
  (begin
    (asserts! (is-eq tx-sender contract-administrator) ERR-UNAUTHORIZED-ACCESS)
    (asserts! (and (>= new-fee-rate (var-get minimum-fee-threshold)) (<= new-fee-rate (var-get maximum-fee-ceiling))) ERR-INVALID-FEE-VALUE)
    (var-set baseline-fee-rate new-fee-rate)
    (ok new-fee-rate)
  )
)

;; Administrative function to configure fee boundary limits
(define-public (admin-configure-fee-boundaries (new-minimum uint) (new-maximum uint))
  (begin
    (asserts! (is-eq tx-sender contract-administrator) ERR-UNAUTHORIZED-ACCESS)
    (asserts! (< new-minimum new-maximum) ERR-INVALID-BOUNDARY-VALUES)
    (asserts! (> new-minimum u0) ERR-INVALID-FEE-VALUE)
    (var-set minimum-fee-threshold new-minimum)
    (var-set maximum-fee-ceiling new-maximum)
    (ok { minimum: new-minimum, maximum: new-maximum })
  )
)

;; Administrative function to set the fee adjustment rate multiplier
(define-public (admin-set-adjustment-rate (new-adjustment-rate uint))
  (begin
    (asserts! (is-eq tx-sender contract-administrator) ERR-UNAUTHORIZED-ACCESS)
    (asserts! (and (> new-adjustment-rate u0) (<= new-adjustment-rate u1000)) ERR-INVALID-MULTIPLIER-VALUE)
    (var-set fee-adjustment-rate new-adjustment-rate)
    (ok new-adjustment-rate)
  )
)

;; Administrative function to configure the adjustment period in blocks
(define-public (admin-configure-adjustment-interval (new-interval-blocks uint))
  (begin
    (asserts! (is-eq tx-sender contract-administrator) ERR-UNAUTHORIZED-ACCESS)
    (asserts! (> new-interval-blocks u0) ERR-INVALID-ADJUSTMENT-PERIOD)
    (var-set blocks-between-adjustments new-interval-blocks)
    (ok new-interval-blocks)
  )
)

;; Administrative function to configure volume discount tiers
(define-public (admin-configure-discount-tier (tier-identifier uint) (volume-threshold uint) (discount-percentage uint))
  (begin
    (asserts! (is-eq tx-sender contract-administrator) ERR-UNAUTHORIZED-ACCESS)
    (asserts! (> tier-identifier u0) ERR-INVALID-FEE-VALUE)
    (asserts! (<= tier-identifier u100) ERR-INVALID-FEE-VALUE)
    (asserts! (> volume-threshold u0) ERR-ZERO-TRANSACTION-VOLUME)
    (asserts! (<= discount-percentage u10000) ERR-INVALID-PERCENTAGE-VALUE)
    (map-set discount-tier-config tier-identifier {
      required-volume-threshold: volume-threshold,
      discount-rate-percentage: discount-percentage
    })
    (ok { tier: tier-identifier, threshold: volume-threshold, discount: discount-percentage })
  )
)

;; Administrative function to reset network statistics (use with caution)
(define-public (admin-reset-network-statistics)
  (begin
    (asserts! (is-eq tx-sender contract-administrator) ERR-UNAUTHORIZED-ACCESS)
    (var-set cumulative-transaction-volume u0)
    (var-set total-transaction-count u0)
    (ok true)
  )
)