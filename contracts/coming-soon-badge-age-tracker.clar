;; title: coming-soon-badge-age-tracker
;; version: 1.0.0
;; summary: Calculates how long 'Work In Progress' shield has been displayed
;; description: This contract tracks project badges and shields, monitoring their lifecycle from
;; creation to removal, with special attention to "Coming Soon" and "WIP" badges that persist for years.

;; constants
;;
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-already-exists (err u202))
(define-constant err-invalid-input (err u203))
(define-constant err-unauthorized (err u204))
(define-constant err-already-removed (err u205))

;; Badge type constants
(define-constant badge-type-wip u1)
(define-constant badge-type-coming-soon u2)
(define-constant badge-type-under-construction u3)
(define-constant badge-type-in-progress u4)
(define-constant badge-type-beta u5)
(define-constant badge-type-alpha u6)
(define-constant badge-type-experimental u7)
(define-constant badge-type-other u99)

;; Age warning thresholds (in blocks, approximately)
;; Assuming ~10 min per block: 6 blocks/hour, 144 blocks/day
(define-constant threshold-warning u4320)    ;; ~30 days
(define-constant threshold-concerning u8640)  ;; ~60 days
(define-constant threshold-ancient u43200)    ;; ~300 days (~1 year)

;; data vars
;;
(define-data-var repository-counter uint u0)
(define-data-var badge-counter uint u0)

;; data maps
;;

;; Repository registry
(define-map repositories
  { repo-id: uint }
  {
    owner: principal,
    name: (string-ascii 100),
    url: (string-ascii 200),
    created-at: uint,
    total-badges: uint,
    active-badges: uint,
    oldest-badge-age: uint
  }
)

;; Badge tracking with lifecycle information
(define-map badges
  { badge-id: uint }
  {
    repo-id: uint,
    badge-type: uint,
    content: (string-utf8 200),
    url: (optional (string-ascii 200)),
    created-at: uint,
    last-updated-at: uint,
    removed-at: (optional uint),
    is-active: bool,
    update-count: uint
  }
)

;; Repository lookup by owner
(define-map owner-repositories
  { owner: principal }
  { repo-ids: (list 50 uint) }
)

;; Badge lookup by repository
(define-map repository-badges
  { repo-id: uint }
  { badge-ids: (list 200 uint) }
)

;; Badge update history
(define-map badge-updates
  { badge-id: uint, update-index: uint }
  {
    updated-at: uint,
    updated-by: principal,
    notes: (string-utf8 300)
  }
)

;; Community reports on stale badges
(define-map badge-staleness-reports
  { badge-id: uint, reporter: principal }
  {
    reported-at: uint,
    is-stale: bool,
    reason: (string-utf8 300)
  }
)

;; public functions
;;

;; Register a new repository for badge tracking
(define-public (register-repository (name (string-ascii 100)) (url (string-ascii 200)))
  (let
    (
      (repo-id (+ (var-get repository-counter) u1))
      (caller tx-sender)
    )
    (asserts! (> (len name) u0) err-invalid-input)
    (asserts! (> (len url) u0) err-invalid-input)
    
    (map-set repositories
      { repo-id: repo-id }
      {
        owner: caller,
        name: name,
        url: url,
        created-at: stacks-block-height,
        total-badges: u0,
        active-badges: u0,
        oldest-badge-age: u0
      }
    )
    
    ;; Update owner's repository list
    (match (map-get? owner-repositories { owner: caller })
      existing-data
        (map-set owner-repositories
          { owner: caller }
          { repo-ids: (unwrap-panic (as-max-len? (append (get repo-ids existing-data) repo-id) u50)) }
        )
      (map-set owner-repositories
        { owner: caller }
        { repo-ids: (list repo-id) }
      )
    )
    
    ;; Initialize empty badge list
    (map-set repository-badges
      { repo-id: repo-id }
      { badge-ids: (list) }
    )
    
    (var-set repository-counter repo-id)
    (ok repo-id)
  )
)

;; Add a badge to track
(define-public (add-badge
  (repo-id uint)
  (badge-type uint)
  (content (string-utf8 200))
  (url (optional (string-ascii 200)))
)
  (let
    (
      (badge-id (+ (var-get badge-counter) u1))
      (repo (unwrap! (map-get? repositories { repo-id: repo-id }) err-not-found))
      (caller tx-sender)
    )
    (asserts! (is-eq caller (get owner repo)) err-unauthorized)
    (asserts! (> (len content) u0) err-invalid-input)
    (asserts! (is-valid-badge-type badge-type) err-invalid-input)
    
    ;; Create badge record
    (map-set badges
      { badge-id: badge-id }
      {
        repo-id: repo-id,
        badge-type: badge-type,
        content: content,
        url: url,
        created-at: stacks-block-height,
        last-updated-at: stacks-block-height,
        removed-at: none,
        is-active: true,
        update-count: u0
      }
    )
    
    ;; Update repository badge list
    (match (map-get? repository-badges { repo-id: repo-id })
      existing-badges
        (map-set repository-badges
          { repo-id: repo-id }
          { badge-ids: (unwrap-panic (as-max-len? (append (get badge-ids existing-badges) badge-id) u200)) }
        )
      (map-set repository-badges
        { repo-id: repo-id }
        { badge-ids: (list badge-id) }
      )
    )
    
    ;; Update repository totals
    (map-set repositories
      { repo-id: repo-id }
      (merge repo {
        total-badges: (+ (get total-badges repo) u1),
        active-badges: (+ (get active-badges repo) u1)
      })
    )
    
    (var-set badge-counter badge-id)
    (try! (update-oldest-badge-age repo-id))
    (ok badge-id)
  )
)

;; Update badge information
(define-public (update-badge
  (badge-id uint)
  (content (string-utf8 200))
  (notes (string-utf8 300))
)
  (let
    (
      (badge (unwrap! (map-get? badges { badge-id: badge-id }) err-not-found))
      (repo-id (get repo-id badge))
      (repo (unwrap! (map-get? repositories { repo-id: repo-id }) err-not-found))
      (caller tx-sender)
      (update-index (+ (get update-count badge) u1))
    )
    (asserts! (is-eq caller (get owner repo)) err-unauthorized)
    (asserts! (get is-active badge) err-already-removed)
    
    ;; Update badge
    (map-set badges
      { badge-id: badge-id }
      (merge badge {
        content: content,
        last-updated-at: stacks-block-height,
        update-count: update-index
      })
    )
    
    ;; Record update history
    (map-set badge-updates
      { badge-id: badge-id, update-index: update-index }
      {
        updated-at: stacks-block-height,
        updated-by: caller,
        notes: notes
      }
    )
    
    (ok true)
  )
)

;; Remove/retire a badge
(define-public (remove-badge (badge-id uint))
  (let
    (
      (badge (unwrap! (map-get? badges { badge-id: badge-id }) err-not-found))
      (repo-id (get repo-id badge))
      (repo (unwrap! (map-get? repositories { repo-id: repo-id }) err-not-found))
      (caller tx-sender)
    )
    (asserts! (is-eq caller (get owner repo)) err-unauthorized)
    (asserts! (get is-active badge) err-already-removed)
    
    ;; Mark badge as removed
    (map-set badges
      { badge-id: badge-id }
      (merge badge {
        removed-at: (some stacks-block-height),
        is-active: false
      })
    )
    
    ;; Update repository active badge count
    (map-set repositories
      { repo-id: repo-id }
      (merge repo { active-badges: (- (get active-badges repo) u1) })
    )
    
    (try! (update-oldest-badge-age repo-id))
    (ok true)
  )
)

;; Report a badge as stale (community function)
(define-public (report-stale-badge
  (badge-id uint)
  (is-stale bool)
  (reason (string-utf8 300))
)
  (let
    (
      (badge (unwrap! (map-get? badges { badge-id: badge-id }) err-not-found))
      (caller tx-sender)
    )
    (asserts! (get is-active badge) err-already-removed)
    
    (map-set badge-staleness-reports
      { badge-id: badge-id, reporter: caller }
      {
        reported-at: stacks-block-height,
        is-stale: is-stale,
        reason: reason
      }
    )
    
    (ok true)
  )
)

;; read only functions
;;

;; Get repository details
(define-read-only (get-repository (repo-id uint))
  (map-get? repositories { repo-id: repo-id })
)

;; Get badge details
(define-read-only (get-badge (badge-id uint))
  (map-get? badges { badge-id: badge-id })
)

;; Get all repositories for an owner
(define-read-only (get-owner-repositories (owner principal))
  (map-get? owner-repositories { owner: owner })
)

;; Get all badges for a repository
(define-read-only (get-repository-badges (repo-id uint))
  (map-get? repository-badges { repo-id: repo-id })
)

;; Get badge update history
(define-read-only (get-badge-update (badge-id uint) (update-index uint))
  (map-get? badge-updates { badge-id: badge-id, update-index: update-index })
)

;; Get staleness report
(define-read-only (get-staleness-report (badge-id uint) (reporter principal))
  (map-get? badge-staleness-reports { badge-id: badge-id, reporter: reporter })
)

;; Calculate badge age in blocks
(define-read-only (get-badge-age (badge-id uint))
  (match (map-get? badges { badge-id: badge-id })
    badge
      (if (get is-active badge)
        (ok (- stacks-block-height (get created-at badge)))
        (ok (- (default-to stacks-block-height (get removed-at badge)) (get created-at badge)))
      )
    err-not-found
  )
)

;; Get badge age status (returns warning level)
(define-read-only (get-badge-age-status (badge-id uint))
  (match (get-badge-age badge-id)
    age
      (ok (if (>= age threshold-ancient)
            u3  ;; Ancient
            (if (>= age threshold-concerning)
              u2  ;; Concerning
              (if (>= age threshold-warning)
                u1  ;; Warning
                u0  ;; Normal
              )
            )
          ))
    error
      (err error)
  )
)

;; Get repository health score (0-10000 where lower is better)
(define-read-only (get-repository-health-score (repo-id uint))
  (match (map-get? repositories { repo-id: repo-id })
    repo
      (let
        (
          (active (get active-badges repo))
          (oldest-age (get oldest-badge-age repo))
        )
        (if (is-eq active u0)
          (ok u0)
          ;; Score increases with badge count and age
          (ok (+ (* active u100) (/ oldest-age u10)))
        )
      )
    err-not-found
  )
)

;; Get badge statistics for a repository
(define-read-only (get-repository-badge-stats (repo-id uint))
  (match (map-get? repositories { repo-id: repo-id })
    repo
      (ok {
        total-badges: (get total-badges repo),
        active-badges: (get active-badges repo),
        oldest-badge-age: (get oldest-badge-age repo),
        health-score: (unwrap-panic (get-repository-health-score repo-id))
      })
    err-not-found
  )
)

;; private functions
;;

;; Validate badge type
(define-private (is-valid-badge-type (badge-type uint))
  (or (is-eq badge-type badge-type-wip)
      (or (is-eq badge-type badge-type-coming-soon)
          (or (is-eq badge-type badge-type-under-construction)
              (or (is-eq badge-type badge-type-in-progress)
                  (or (is-eq badge-type badge-type-beta)
                      (or (is-eq badge-type badge-type-alpha)
                          (or (is-eq badge-type badge-type-experimental)
                              (is-eq badge-type badge-type-other))))))))
)

;; Update the oldest badge age for a repository
(define-private (update-oldest-badge-age (repo-id uint))
  (match (map-get? repository-badges { repo-id: repo-id })
    badge-list
      (let
        (
          (oldest-age (fold find-oldest-active-badge (get badge-ids badge-list) u0))
        )
        (match (map-get? repositories { repo-id: repo-id })
          repo
            (begin
              (map-set repositories
                { repo-id: repo-id }
                (merge repo { oldest-badge-age: oldest-age })
              )
              (ok true)
            )
          err-not-found
        )
      )
    err-not-found
  )
)

;; Helper to find oldest active badge
(define-private (find-oldest-active-badge (badge-id uint) (current-max uint))
  (match (map-get? badges { badge-id: badge-id })
    badge
      (if (get is-active badge)
        (let
          (
            (age (- stacks-block-height (get created-at badge)))
          )
          (if (> age current-max)
            age
            current-max
          )
        )
        current-max
      )
    current-max
  )
)

